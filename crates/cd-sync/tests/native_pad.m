// Exercise actual AppKit actions and the command buffer after its autorelease pool drains.
#import "pad.m"
#include <assert.h>
#include <string.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc == 2);
        setenv("CROSSDEVICE_TEST_BACKGROUND", "1", 1);
        assert(cd_ui_open(1, NULL));
        assert(!ui.window.visible && !ui.window.keyWindow);
        cd_ui_state("local", 0);
        [ui.primary performClick:nil];
        assert(strcmp(cd_ui_command(), "handoff") == 0);
        // Focus can be lost after the request leaves the UI but before pending reaches it.
        [ui windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:ui.window]];
        const char *cancel = cd_ui_command();
        assert(cancel && strcmp(cancel, "take") == 0);
        cd_ui_state("pending", 1);
        cd_ui_state("remote", 1);
        assert(!ui.active);
        cd_ui_state("local", 1);
        [ui.primary performClick:nil];
        assert(strcmp(cd_ui_command(), "handoff") == 0);
        cd_ui_state("pending", 2);
        cd_ui_inbox(1);
        assert([ui.pad.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]);
        cd_ui_state("remote", 2);
        ui.entry.stringValue = @"跨设备窗口输入 🦀";
        [ui.entry sendAction:ui.entry.action to:ui];
        assert(strcmp(cd_ui_command(), "text 跨设备窗口输入 🦀") == 0);
        NSPoint point = [ui.pad convertPoint:NSMakePoint(NSMidX(ui.pad.bounds), NSMidY(ui.pad.bounds)) toView:nil];
        NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point
            modifierFlags:0 timestamp:0 windowNumber:ui.window.windowNumber context:nil
            eventNumber:1 clickCount:1 pressure:1];
        [ui.pad mouseDown:click];
        assert(strncmp(cd_ui_command(), "move ", 5) == 0);
        assert(strcmp(cd_ui_command(), "click left") == 0);
        [ui.primary performClick:nil];
        assert(strcmp(cd_ui_command(), "return") == 0);
        cd_ui_state("pending", 3);
        [ui windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:ui.window]];
        assert(strcmp(cd_ui_command(), "take") == 0);
        cd_ui_state("remote", 3);
        assert(!ui.active);
        cd_ui_state("local", 4);
        cd_ui_state("remote", 4);
        assert(!ui.active);
        cd_ui_state("remote", 1);
        assert(!ui.active);
        [ui lockSession:nil];
        [ui sleep:nil];
        [ui wake:nil];
        [ui unlockSession:nil];
        assert(strcmp(cd_ui_command(), "lock") == 0);
        assert(strcmp(cd_ui_command(), "suspend") == 0);
        assert(strcmp(cd_ui_command(), "resume") == 0);
        assert(strcmp(cd_ui_command(), "unlock") == 0);
        cd_ui_close();
        assert(cd_ui_open(0, argv[1]));
        cd_ui_pump();
        assert(!ui.window.visible && !ui.window.keyWindow);
        cd_ui_close();
    }
}
