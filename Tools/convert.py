import sys
import torch
import onnx
import coremltools as ct
import restormer_arch
from DocShadow.models import DocShadow
from DocShadow.models.backbone import LayerNorm2d
from DocShadow.models.model import WithBias_LayerNorm

torch.set_num_threads(3)

def normalize(self, x):
    delta = x - x.mean(-1, keepdim=True)
    return delta / torch.sqrt(delta.square().mean(-1, keepdim=True) + 1e-5) * self.weight + self.bias

def channel_norm(self, x):
    delta = x - x.mean(1, keepdim=True)
    normalized = delta / torch.sqrt(delta.square().mean(1, keepdim=True) + self.eps)
    return normalized * self.weight[None,:,None,None] + self.bias[None,:,None,None]

WithBias_LayerNorm.forward = normalize
restormer_arch.WithBias_LayerNorm.forward = normalize
LayerNorm2d.forward = channel_norm

class Restore(torch.nn.Module):
    def __init__(self, name):
        super().__init__()
        self.deblur = name == "DocRes"
        if self.deblur:
            self.net = restormer_arch.Restormer(inp_channels=6, out_channels=3, dim=48,
                num_blocks=[2,3,3,4], num_refinement_blocks=4, heads=[1,2,4,8],
                ffn_expansion_factor=2.66, bias=False, LayerNorm_type="WithBias", dual_pixel_task=True)
            checkpoint = torch.load("docres.pkl", weights_only=True, map_location="cpu")
            self.net.load_state_dict({k.removeprefix("module."):v for k,v in checkpoint["model_state"].items()})
            sobel = torch.tensor([[-1.,0,1],[-2,0,2],[-1,0,1]])
            self.register_buffer("sx", sobel.expand(3,1,3,3).contiguous())
            self.register_buffer("sy", sobel.T.expand(3,1,3,3).contiguous())
        else:
            self.net = DocShadow()
            weights = {v.name:torch.from_numpy(onnx.numpy_helper.to_array(v).copy())
                       for v in onnx.load("fs.onnx").graph.initializer}
            weights["backbone.coefficient_1_0"] = torch.stack(
                [weights.pop("onnx::Mul_12850").flatten(), weights.pop("onnx::Mul_12854").flatten()])
            self.net.load_state_dict(weights)
            self.net.trans_high.spp_img.interpolation_type = "bilinear"

    def forward(self, image):
        if self.deblur:
            # DocRes expects BGR and a three-channel Sobel prompt.
            bgr = torch.flip(image, [1])
            def edge(kernel):
                return torch.nn.functional.conv2d(bgr, kernel, padding=1, groups=3).abs().clamp(0,1)
            e = (edge(self.sx)+edge(self.sy))*0.5
            mono = 0.114*e[:,0:1]+0.587*e[:,1:2]+0.299*e[:,2:3]
            inputs = torch.cat([bgr,mono,mono,mono],1)
            return torch.flip(self.net(inputs),[1]).clamp(0,1)
        return self.net(image).clamp(0,1)

class Scale(torch.nn.Module):
    def forward(self, x):
        return x * 255.

name = sys.argv[1]
with torch.no_grad():
    model = Restore(name).eval()
    image = torch.ones(1,3,256,256)
    image[:,:,:,:120] *= 0.62
    image[:,:,20:220:12,30:226] = 0.05
    expected = model(image)
    assert expected.isfinite().all() and expected.std() > 0.01
    traced = torch.jit.trace(torch.nn.Sequential(model, Scale()), image, check_trace=False)
    converted = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=image.shape, scale=1/255.)],
        outputs=[ct.ImageType(name="restored")], minimum_deployment_target=ct.target.iOS17,
        convert_to="mlprogram", skip_model_load=True)
    converted.save(name+".mlpackage")
