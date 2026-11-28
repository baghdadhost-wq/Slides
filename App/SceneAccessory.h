#import <UIKit/UIKit.h>
#import <objc/message.h>

// The SDK 26 build uses the public UIKit 27 selectors when running on iOS 27.
static inline id _Nullable SlidesRegisterExternalScene(UIViewController * _Nonnull host,
                                                        UISceneConfiguration * _Nonnull configuration) {
    Class type = NSClassFromString(@"UISceneAccessory");
    SEL create = NSSelectorFromString(@"externalNonInteractiveSceneAccessoryWithConfiguration:");
    SEL attach = NSSelectorFromString(@"registerSceneAccessory:");
    if (![type respondsToSelector:create] || ![host respondsToSelector:attach]) { return nil; }
    id (*invoke)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
    id accessory = invoke(type, create, configuration);
    return accessory ? invoke(host, attach, accessory) : nil;
}
