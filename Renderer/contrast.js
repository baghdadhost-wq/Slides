// Apply a legibility correction only where a text run overlaps a similar color.
// Sampling the rendered slide also covers photographs, gradients and group transforms.
const linear = Array.from({length: 256}, (_, byte) => {
    const s = byte / 255;
    return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
});
function luminance(r, g, b) {
    return .2126 * linear[Math.round(r)] + .7152 * linear[Math.round(g)] + .0722 * linear[Math.round(b)];
}
function ratio(a, b) { return (Math.max(a, b) + .05) / (Math.min(a, b) + .05); }

export function protectSlideText(canvas) {
    const ctx = canvas.getContext('2d', {willReadFrequently: true});
    const paint = ctx.fillText.bind(ctx);
    const swatch = document.createElement('canvas');
    swatch.width = swatch.height = 1;
    const colors = swatch.getContext('2d', {willReadFrequently: true});
    const cache = new Map();
    ctx.fillText = function(text, x, y, ...extra) {
        const draw = () => paint(text, x, y, ...extra);
        if (!String(text).trim() || typeof ctx.fillStyle !== 'string') return draw();
        const style = ctx.fillStyle;
        if (!cache.has(style)) {
            colors.clearRect(0, 0, 1, 1);
            colors.fillStyle = style;
            colors.fillRect(0, 0, 1, 1);
            cache.set(style, colors.getImageData(0, 0, 1, 1).data);
        }
        const [r, g, b, a] = cache.get(style);
        if (a * ctx.globalAlpha === 0) return draw();
        const m = ctx.measureText(text);
        const mat = ctx.getTransform();
        const left = x - m.actualBoundingBoxLeft, right = x + m.actualBoundingBoxRight;
        const top = y - m.actualBoundingBoxAscent, bottom = y + m.actualBoundingBoxDescent;
        const corners = [[left, top], [left, bottom], [right, top], [right, bottom]]
            .map(([x,y]) => mat.transformPoint({x,y}));
        const x0 = Math.max(0, Math.floor(Math.min(...corners.map(p => p.x))));
        const x1 = Math.min(canvas.width, Math.ceil(Math.max(...corners.map(p => p.x))));
        const y0 = Math.max(0, Math.floor(Math.min(...corners.map(p => p.y))));
        const y1 = Math.min(canvas.height, Math.ceil(Math.max(...corners.map(p => p.y))));
        if (x1 <= x0 || y1 <= y0) return draw();
        const w = x1 - x0, h = y1 - y0;
        const pixels = ctx.getImageData(x0, y0, w, h).data;
        let min = 1, max = 0, weak = 0, total = 0;
        const opacity = a / 255 * ctx.globalAlpha;
        for (let row = 0; row < h; row += Math.max(1, Math.floor(h / 7))) {
            for (let col = 0; col < w; col += Math.max(1, Math.floor(w / 32))) {
                const i = (row * w + col) * 4, alpha = pixels[i+3] / 255;
                const R = pixels[i]*alpha + 255*(1-alpha), G = pixels[i+1]*alpha + 255*(1-alpha), B = pixels[i+2]*alpha + 255*(1-alpha);
                const bg = luminance(R,G,B);
                const fg = luminance(r*opacity+R*(1-opacity), g*opacity+G*(1-opacity), b*opacity+B*(1-opacity));
                min = Math.min(min, bg); max = Math.max(max, bg);
                if (ratio(fg, bg) < 4.5) weak++;
                total++;
            }
        }
        if (weak / total < .04) return draw();
        ctx.save();
        try {
            ctx.globalAlpha = 1;
            const black = ratio(0, min), white = ratio(1, max);
            if (Math.max(black, white) >= 4.5) {
                ctx.fillStyle = black >= white ? '#000' : '#fff';
            } else {
                // One ink alone cannot stay visible on both halves of a mixed image.
                ctx.fillStyle = '#fff';
                ctx.strokeStyle = '#000';
                ctx.lineJoin = 'round';
                ctx.lineWidth = Math.max(1.5, (bottom-top) * .12);
                ctx.strokeText(text, x, y, ...extra);
            }
            draw();
        } finally { ctx.restore(); }
    };
}
