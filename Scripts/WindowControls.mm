#import <AppKit/AppKit.h>
#include <initializer_list>

// Qt's Cocoa backend exposes the native NSView as the QWidget window ID.
void installWindowControls(void *nativeView) {
    NSWindow *window = [(__bridge NSView *)nativeView window];
    if (!window || !(window.styleMask & NSWindowStyleMaskTitled)) return;
    const NSWindowStyleMask buttons = NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    if ((window.styleMask & buttons) != buttons) window.styleMask |= buttons;
    for (NSWindowButton kind : {NSWindowCloseButton, NSWindowMiniaturizeButton}) {
        NSButton *button = [window standardWindowButton:kind];
        button.hidden = NO;
        button.enabled = YES;
    }
    [window standardWindowButton:NSWindowZoomButton].hidden = YES;
}
