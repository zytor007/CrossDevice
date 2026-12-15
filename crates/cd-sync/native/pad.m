// AppKit runs on the cd-peer main thread. All input stays inside these two views.
#import <AppKit/AppKit.h>

@interface CDPad : NSView
@property NSTrackingArea *tracking;
@property BOOL fileInbox;
@end

@interface CDNote : NSTextView
@property NSPoint peerPoint;
@property BOOL showPeer;
@end

@interface CDWindow : NSObject <NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate>
@property NSWindow *window;
@property NSTextField *status;
@property NSTextField *feedback;
@property NSTextField *entry;
@property NSButton *primary;
@property NSButton *secondary;
@property CDNote *note;
@property CDPad *pad;
@property NSString *path;
@property NSString *error;
@property NSData *saved;
@property NSMutableArray<NSString *> *commands;
@property BOOL controller;
@property BOOL active;
@property BOOL applyingRemoteEdit;
@property BOOL edgeArmed;
@property BOOL requested;
@property BOOL withdrawing;
@property NSString *edge;
@property NSString *phase;
@property unsigned long long serial;
@property unsigned long long blocked;
@property NSTimeInterval previewAt;
- (void)enqueue:(NSString *)command;
- (void)take;
@end

static CDWindow *ui;

@implementation CDPad
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.tracking) [self removeTrackingArea:self.tracking];
    self.tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:self.tracking];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    [ui enqueue:@"drag on"];
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender { [ui enqueue:@"drag off"]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [ui enqueue:@"drag off"];
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if (urls.count != 1 || !urls.firstObject.path.length) {
        ui.feedback.stringValue = @"每次可拖入一个文件";
        return NO;
    }
    [ui enqueue:[@"file " stringByAppendingString:urls.firstObject.path]];
    ui.feedback.stringValue = [@"正在发送 · " stringByAppendingString:urls.firstObject.lastPathComponent];
    return YES;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)drawRect:(NSRect)dirty {
    [NSColor.textBackgroundColor setFill];
    NSRectFill(dirty);
    [NSColor.separatorColor setFill];
    for (CGFloat x = 11; x < NSWidth(self.bounds); x += 16) {
        for (CGFloat y = 11; y < NSHeight(self.bounds); y += 16)
            NSRectFill(NSMakeRect(x, y, 1, 1));
    }
    [NSColor.controlAccentColor setFill];
    CGFloat w = NSWidth(self.bounds), h = NSHeight(self.bounds);
    if ([ui.edge isEqual:@"left"]) NSRectFill(NSMakeRect(0, 0, 5, h));
    if ([ui.edge isEqual:@"right"]) NSRectFill(NSMakeRect(w-5, 0, 5, h));
    if ([ui.edge isEqual:@"top"]) NSRectFill(NSMakeRect(0, 0, w, 5));
    if ([ui.edge isEqual:@"bottom"]) NSRectFill(NSMakeRect(0, h-5, w, 5));
    NSString *title = ui.active ? @"正在控制对方便笺" : @"触控区域";
    NSString *hint = ui.active ? @"移动指针、点击或滚动" :
        (self.fileInbox ? @"可拖入一个文件，或申请交接后输入" : @"申请交接后可移动、点击和滚动");
    NSDictionary *heading = @{NSFontAttributeName:[NSFont systemFontOfSize:20 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName:NSColor.labelColor};
    NSDictionary *caption = @{NSFontAttributeName:[NSFont systemFontOfSize:13],
        NSForegroundColorAttributeName:NSColor.secondaryLabelColor};
    CGFloat mid = NSMidY(self.bounds);
    [title drawAtPoint:NSMakePoint((NSWidth(self.bounds)-[title sizeWithAttributes:heading].width)/2, mid-24)
        withAttributes:heading];
    [hint drawAtPoint:NSMakePoint((NSWidth(self.bounds)-[hint sizeWithAttributes:caption].width)/2, mid+9)
        withAttributes:caption];
}
- (void)moved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) return;
    CGFloat x = p.x / MAX(1, NSWidth(self.bounds) - 1);
    CGFloat y = p.y / MAX(1, NSHeight(self.bounds) - 1);
    long px = lround(MIN(1, x) * 65535), py = lround(MIN(1, y) * 65535);
    CGFloat distance = [ui.edge isEqual:@"left"] ? p.x : [ui.edge isEqual:@"right"] ?
        NSWidth(self.bounds) - p.x : [ui.edge isEqual:@"top"] ? p.y : NSHeight(self.bounds) - p.y;
    if (distance > 14 && [ui.phase isEqual:@"local"] && ui.window.isKeyWindow && !NSEvent.pressedMouseButtons) ui.edgeArmed = YES;
    if (!ui.active && ui.edgeArmed && ui.window.isKeyWindow &&
        [ui.phase isEqual:@"local"] && ui.edge.length && distance <= 5 && !NSEvent.pressedMouseButtons) {
        ui.edgeArmed = NO;
        [ui enqueue:[NSString stringWithFormat:@"border %@ %ld %ld", ui.edge, px, py]];
    }
    if (ui.active) {
        [ui enqueue:[NSString stringWithFormat:@"move %ld %ld", px, py]];
    }
    if (ui.controller && [ui.phase isEqual:@"pending"] && event.timestamp - ui.previewAt >= 0.016) {
        ui.previewAt = event.timestamp;
        [ui enqueue:[NSString stringWithFormat:@"preview %llu %ld %ld", ui.serial, px, py]];
    }
}
- (void)mouseMoved:(NSEvent *)event { [self moved:event]; }
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    [self moved:event];
    if (ui.active) [ui enqueue:@"click left"];
}
- (void)rightMouseDown:(NSEvent *)event {
    [self moved:event];
    if (ui.active) [ui enqueue:@"click right"];
}
- (void)scrollWheel:(NSEvent *)event {
    if (!ui.active || event.scrollingDeltaY == 0) return;
    CGFloat lines = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 8.0 : 1.0);
    NSInteger n = lround(MAX(-120, MIN(120, lines)));
    if (n) [ui enqueue:[NSString stringWithFormat:@"scroll %ld", (long)n]];
}
- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 53) { [ui take]; return; }
    if (!ui.active) return;
    NSDictionary *special = @{@36:@"enter", @76:@"enter", @48:@"tab", @51:@"backspace",
        @123:@"left", @124:@"right", @125:@"down", @126:@"up"};
    NSString *key = special[@(event.keyCode)];
    if (key) {
        [ui enqueue:[@"key " stringByAppendingString:key]];
    } else if (!(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))
               && event.characters.length > 0) {
        [ui enqueue:[@"text " stringByAppendingString:event.characters]];
    }
}
@end

@implementation CDNote
- (void)keyDown:(NSEvent *)event { [ui take]; [super keyDown:event]; }
- (void)mouseDown:(NSEvent *)event { [ui take]; [super mouseDown:event]; }
- (void)rightMouseDown:(NSEvent *)event { [ui take]; [super rightMouseDown:event]; }
- (void)scrollWheel:(NSEvent *)event { [ui take]; [super scrollWheel:event]; }
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    if (self.showPeer) {
        [NSColor.controlAccentColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(self.peerPoint.x - 4,
            self.peerPoint.y - 4, 8, 8)] fill];
    }
}
@end

@implementation CDWindow
- (void)enqueue:(NSString *)command {
    if ([command isEqual:@"handoff"] || [command hasPrefix:@"border "]) {
        if (self.withdrawing) return;
        self.requested = YES;
    }
    if ([command hasPrefix:@"move "] && [self.commands.lastObject hasPrefix:@"move "])
        [self.commands removeLastObject];
    if ([command hasPrefix:@"preview "] && [self.commands.lastObject hasPrefix:@"preview "])
        [self.commands removeLastObject];
    if (self.commands.count >= 128) {
        [self.commands removeAllObjects];
        self.active = NO;
        self.blocked = self.serial;
        [self.commands addObject:@"take"];
        return;
    }
    [self.commands addObject:command];
}
- (void)take {
    self.edgeArmed = NO;
    if (!self.active && !self.requested && ![self.phase isEqual:@"pending"]) return;
    self.withdrawing = self.requested;
    self.requested = NO;
    self.blocked = self.serial;
    self.active = NO;
    self.entry.enabled = NO;
    self.note.showPeer = NO;
    [self.note setNeedsDisplay:YES];
    // Preserve queued lock/sleep notifications while discarding stale input.
    [self.commands filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *cmd, NSDictionary *_) {
        return [@[@"lock", @"unlock", @"suspend", @"resume", @"quit"] containsObject:cmd];
    }]];
    [self enqueue:@"take"];
}
- (void)firstAction:(id)sender {
    if ([self.phase isEqual:@"pending"] && !self.controller)
        [self enqueue:[NSString stringWithFormat:@"accept %llu", self.serial]];
    else if ([self.phase isEqual:@"local"] && self.controller) [self enqueue:@"handoff"];
    else if (self.active && self.controller) { self.active = NO; [self enqueue:@"return"]; }
    else [self take];
}
- (void)secondAction:(id)sender {
    if (self.controller) {
        if (!self.pad.fileInbox) return;
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = @"发送到对方收件箱";
        panel.prompt = @"发送";
        [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
            if (result == NSModalResponseOK && panel.URL.isFileURL) {
                [self enqueue:[@"file " stringByAppendingString:panel.URL.path]];
                self.feedback.stringValue = [@"正在发送 · " stringByAppendingString:panel.URL.lastPathComponent];
            }
        }];
        return;
    }
    [self enqueue:[NSString stringWithFormat:@"reject %llu", self.serial]];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)selector {
    if (selector == @selector(cancelOperation:)) {
        [self take];
        [self.window makeFirstResponder:self.pad];
        return YES;
    }
    return NO;
}
- (void)sendText:(id)sender {
    NSString *text = self.entry.stringValue;
    if (!self.active || !text.length) return;
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4096 ||
        [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        self.feedback.stringValue = @"每次可发送一行、最多 4096 字节的文字";
        return;
    }
    [self enqueue:[@"text " stringByAppendingString:text]];
    self.entry.stringValue = @"";
    [self.window makeFirstResponder:self.pad];
}
- (void)windowDidResignKey:(NSNotification *)notification {
    [self take];
}
- (void)windowDidEnterFullScreen:(NSNotification *)notification { [self enqueue:@"fullscreen on"]; }
- (void)windowDidExitFullScreen:(NSNotification *)notification { [self enqueue:@"fullscreen off"]; }
- (void)sleep:(NSNotification *)notification {
    [self take];
    [self enqueue:@"suspend"];
}
- (void)wake:(NSNotification *)notification { [self enqueue:@"resume"]; }
- (void)lockSession:(NSNotification *)notification {
    [self take];
    [self enqueue:@"lock"];
}
- (void)lockedDesktop:(NSNotification *)notification {
    [self take];
    [self enqueue:@"quit"];
}
- (void)unlockSession:(NSNotification *)notification { [self enqueue:@"unlock"]; }
- (void)windowWillClose:(NSNotification *)notification {
    self.active = NO;
    [self.commands removeAllObjects];
    [self enqueue:@"quit"];
}
- (void)quit:(id)sender { [self.window performClose:sender]; }
- (BOOL)textView:(NSTextView *)textView shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)text {
    if (!self.applyingRemoteEdit) [self take];
    return YES;
}
- (void)textDidChange:(NSNotification *)notification {
    NSError *error = nil;
    NSData *disk = [NSData dataWithContentsOfFile:self.path options:0 error:&error];
    if (![self.saved isEqualToData:disk]) {
        self.error = error.localizedDescription ?: @"便笺已在其他程序中修改，请重新打开";
        return;
    }
    NSData *edited = [self.note.string dataUsingEncoding:NSUTF8StringEncoding];
    if ([edited writeToFile:self.path options:NSDataWritingAtomic error:&error]) self.saved = edited;
    else self.error = error.localizedDescription;
}
@end

// UTF8String may allocate inside an autorelease pool. Own the bytes until Rust
// has consumed the response, including strings that require UTF-8 conversion.
static char *lastResult;
static const char *retainUTF8(NSString *value) {
    free(lastResult);
    lastResult = value ? strdup(value.UTF8String) : NULL;
    return lastResult;
}
const char *cd_ui_error(void) {
    @autoreleasepool { return ui.error ? retainUTF8(ui.error) : NULL; }
}

int cd_ui_open(int controller, const char *path) {
    @autoreleasepool {
        if (![NSThread isMainThread]) return 0;
        [NSApplication sharedApplication];
        if (NSScreen.screens.count == 0) return 0;
        BOOL backgroundTest = getenv("CROSSDEVICE_TEST_BACKGROUND") != NULL;
        [NSApp setActivationPolicy:backgroundTest ? NSApplicationActivationPolicyProhibited : NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        ui = [CDWindow new];
        ui.controller = controller;
        ui.commands = [NSMutableArray array];
        ui.phase = @"local";
        ui.edgeArmed = YES;
        NSString *initialText = nil;
        if (path) {
            ui.path = [NSString stringWithUTF8String:path];
            NSError *error = nil;
            ui.saved = [NSData dataWithContentsOfFile:ui.path options:0 error:&error];
            initialText = ui.saved ? [[NSString alloc] initWithData:ui.saved encoding:NSUTF8StringEncoding] : nil;
            if (!initialText) {
                ui.error = error.localizedDescription ?: @"便笺需要使用 UTF-8 编码";
                return 0;
            }
        }
        ui.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 620, 400)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
            backing:NSBackingStoreBuffered defer:NO];
        ui.window.releasedWhenClosed = NO;
        ui.window.minSize = NSMakeSize(520, 300);
        ui.window.title = controller ? @"CrossDevice · 输入面板" :
            [@"CrossDevice · " stringByAppendingString:ui.path.lastPathComponent];
        ui.window.delegate = ui;
        ui.window.acceptsMouseMovedEvents = YES;
        NSMenu *bar = [[NSMenu alloc] initWithTitle:@""];
        NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"CrossDevice"];
        NSMenuItem *quit = [appMenu addItemWithTitle:@"结束会话" action:@selector(quit:) keyEquivalent:@"q"];
        quit.target = ui;
        [bar addItemWithTitle:@"CrossDevice" action:NULL keyEquivalent:@""].submenu = appMenu;
        NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
        [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"拷贝" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
        [bar addItemWithTitle:@"编辑" action:NULL keyEquivalent:@""].submenu = edit;
        [NSApp setMainMenu:bar];
        NSView *root = ui.window.contentView;
        ui.status = [NSTextField wrappingLabelWithString:@""];
        ui.status.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
        ui.status.frame = NSMakeRect(18, 342, 380, 44);
        ui.status.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
        [root addSubview:ui.status];
        ui.primary = [NSButton buttonWithTitle:@"申请交接" target:ui action:@selector(firstAction:)];
        ui.primary.frame = NSMakeRect(403, 354, 108, 30);
        ui.secondary = [NSButton buttonWithTitle:@"拒绝" target:ui action:@selector(secondAction:)];
        ui.secondary.frame = NSMakeRect(515, 354, 85, 30);
        for (NSButton *b in @[ui.primary, ui.secondary]) {
            b.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
            [root addSubview:b];
        }
        ui.feedback = [NSTextField labelWithString:controller ? @"输入面板只控制对方共享的便笺" : @"便笺的更改会自动保存到本机"];
        ui.feedback.frame = NSMakeRect(18, controller ? 49 : 12, 584, 19);
        ui.feedback.autoresizingMask = NSViewWidthSizable;
        ui.feedback.font = [NSFont systemFontOfSize:12];
        ui.feedback.textColor = NSColor.secondaryLabelColor;
        ui.feedback.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [root addSubview:ui.feedback];
        if (controller) {
            ui.pad = [[CDPad alloc] initWithFrame:NSMakeRect(16, 79, 588, 256)];
            ui.pad.wantsLayer = YES;
            ui.pad.layer.cornerRadius = 10;
            ui.pad.layer.masksToBounds = YES;
            [ui.pad setAccessibilityLabel:@"远程便笺触控区域"];
            ui.pad.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [root addSubview:ui.pad];
            ui.entry = [[NSTextField alloc] initWithFrame:NSMakeRect(16, 14, 588, 28)];
            ui.entry.placeholderString = @"输入或粘贴一行文字，按回车发送";
            ui.entry.autoresizingMask = NSViewWidthSizable;
            ui.entry.target = ui;
            ui.entry.delegate = ui;
            ui.entry.action = @selector(sendText:);
            [root addSubview:ui.entry];
            [ui.window makeFirstResponder:ui.pad];
        } else {
            NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 40, 588, 295)];
            scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            scroll.hasVerticalScroller = YES;
            ui.note = [[CDNote alloc] initWithFrame:scroll.contentView.bounds];
            ui.note.richText = NO;
            ui.note.verticallyResizable = YES;
            ui.note.horizontallyResizable = NO;
            ui.note.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
            ui.note.textContainer.containerSize = NSMakeSize(NSWidth(scroll.contentView.bounds), CGFLOAT_MAX);
            ui.note.textContainer.widthTracksTextView = YES;
            ui.note.autoresizingMask = NSViewWidthSizable;
            ui.note.font = [NSFont systemFontOfSize:16];
            ui.note.textContainerInset = NSMakeSize(12, 12);
            ui.note.string = initialText;
            ui.note.selectedRange = NSMakeRange(initialText.length, 0);
            ui.note.delegate = ui;
            scroll.documentView = ui.note;
            [root addSubview:scroll];
            [ui.window makeFirstResponder:ui.note];
        }
        NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
        [nc addObserver:ui selector:@selector(sleep:) name:NSWorkspaceWillSleepNotification object:nil];
        [nc addObserver:ui selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
        [nc addObserver:ui selector:@selector(lockSession:) name:NSWorkspaceSessionDidResignActiveNotification object:nil];
        [nc addObserver:ui selector:@selector(unlockSession:) name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];
        [NSDistributedNotificationCenter.defaultCenter addObserver:ui selector:@selector(lockedDesktop:) name:@"com.apple.screenIsLocked" object:nil];
        [ui.window center];
        // Even an ordered-back window can become key and receive real typing.
        // Scripted checks exercise the same views without ordering them onscreen.
        if (!backgroundTest) {
            [ui.window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
        }
        return 1;
    }
}

void cd_ui_edge(const char *edge) {
    @autoreleasepool {
        ui.edge = [NSString stringWithUTF8String:edge];
        ui.edgeArmed = NO;
        [ui.pad setNeedsDisplay:YES];
        if ([ui.phase isEqual:@"local"] && ui.controller)
            ui.status.stringValue = ui.edge.length ? @"移到彩色边缘申请交接 · Esc 收回" : @"点「申请交接」开始 · Esc 收回";
    }
}

void cd_ui_state(const char *state, unsigned long long serial) {
    @autoreleasepool {
        if (serial < ui.serial) return;
        NSString *next = [NSString stringWithUTF8String:state];
        if (ui.withdrawing && ([next isEqual:@"pending"] || [next isEqual:@"remote"])) return;
        ui.withdrawing = NO;
        ui.requested = NO;
        ui.phase = next;
        ui.edgeArmed = NO;
        ui.serial = serial;
        BOOL local = [ui.phase isEqual:@"local"];
        BOOL pending = [ui.phase isEqual:@"pending"] && serial > ui.blocked;
        if (local || [ui.phase isEqual:@"returning"] || [ui.phase isEqual:@"suspended"])
            ui.blocked = MAX(ui.blocked, serial);
        ui.active = [ui.phase isEqual:@"remote"] && serial > ui.blocked;
        [ui.pad setNeedsDisplay:YES];
        ui.note.showPeer = NO;
        [ui.note setNeedsDisplay:YES];
        ui.entry.enabled = ui.active;
        ui.primary.enabled = ui.active || (ui.controller ? local : pending);
        ui.secondary.hidden = ui.controller ? !ui.pad.fileInbox : !pending;
        ui.secondary.title = ui.controller ? @"发送文件…" : @"拒绝";
        ui.primary.title = ui.active ? (ui.controller ? @"归还控制" : @"收回控制") : (ui.controller ? @"申请交接" : @"允许本次交接");
        if (ui.active) {
            ui.status.stringValue = ui.controller ? @"已交接 · 在面板中输入，Esc 收回" :
                @"对端正在编辑 · 在便笺中操作可收回控制";
        } else if (pending) {
            ui.status.stringValue = ui.controller ? @"等待接收端确认" : @"对端请求编辑这份便笺";
        } else if (local) {
            ui.status.stringValue = ui.controller ? (ui.edge.length ? @"移到彩色边缘申请交接 · Esc 收回" : @"点「申请交接」开始 · Esc 收回") : @"本机控制 · 便笺自动保存";
        } else {
            ui.status.stringValue = [ui.phase isEqual:@"suspended"] ? @"会话已挂起" : @"正在归还控制";
        }
    }
}

void cd_ui_pump(void) {
    @autoreleasepool {
        for (int n = 0; n < 32; n++) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast
                inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!ev) break;
            if (ev.type == NSEventTypeKeyDown && ev.keyCode == 53 && ev.window == ui.window) {
                [ui take];
                continue;
            }
            [NSApp sendEvent:ev];
        }
        [NSApp updateWindows];
    }
}

const char *cd_ui_command(void) {
    @autoreleasepool {
        if (!ui.commands.count) return NULL;
        const char *message = retainUTF8(ui.commands.firstObject);
        [ui.commands removeObjectAtIndex:0];
        return message;
    }
}

void cd_ui_text(const char *text) {
    @autoreleasepool {
        if (!ui.active) return;
        ui.applyingRemoteEdit = YES;
        [ui.note insertText:[NSString stringWithUTF8String:text] replacementRange:ui.note.selectedRange];
        ui.applyingRemoteEdit = NO;
    }
}
void cd_ui_move(unsigned short x, unsigned short y) {
    @autoreleasepool {
        if (!ui.active) return;
        NSRect r = ui.note.visibleRect;
        ui.note.peerPoint = NSMakePoint(NSMinX(r) + x / 65535.0 * MAX(0, NSWidth(r) - 1),
            NSMinY(r) + y / 65535.0 * MAX(0, NSHeight(r) - 1));
        ui.note.showPeer = YES;
        [ui.note setNeedsDisplay:YES];
    }
}
void cd_ui_click(int right) {
    @autoreleasepool {
        if (!ui.active || !ui.note.showPeer) return;
        NSUInteger caret = [ui.note characterIndexForInsertionAtPoint:ui.note.peerPoint];
        ui.note.selectedRange = NSMakeRange(MIN(caret, ui.note.string.length), 0);
        if (right) [ui.note selectWord:nil];
    }
}
void cd_ui_scroll(short lines) {
    @autoreleasepool {
        if (!ui.active) return;
        NSPoint origin = ui.note.visibleRect.origin;
        origin.y -= lines * 16;
        [ui.note scrollPoint:origin];
    }
}
void cd_ui_key(int key) {
    @autoreleasepool {
        if (!ui.active) return;
        ui.applyingRemoteEdit = YES;
        switch (key) {
        case 0: [ui.note insertNewline:nil]; break;
        case 1: [ui.note insertTabIgnoringFieldEditor:nil]; break;
        case 2: [ui.note deleteBackward:nil]; break;
        case 3: [ui.note moveLeft:nil]; break;
        case 4: [ui.note moveRight:nil]; break;
        case 5: [ui.note moveUp:nil]; break;
        case 6: [ui.note moveDown:nil]; break;
        }
        ui.applyingRemoteEdit = NO;
    }
}
void cd_ui_inbox(int enabled) {
    @autoreleasepool {
        ui.pad.fileInbox = enabled;
        if (ui.controller) ui.secondary.hidden = !enabled;
        [ui.pad setNeedsDisplay:YES];
        if (enabled) {
            [ui.pad registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
            ui.pad.toolTip = @"拖入单个文件以发送到对端收件箱";
        } else [ui.pad unregisterDraggedTypes];
    }
}
void cd_ui_message(const char *text) {
    @autoreleasepool { ui.feedback.stringValue = [NSString stringWithUTF8String:text]; }
}
void cd_ui_close(void) {
    @autoreleasepool {
        if (!ui) return;
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:ui];
        [NSDistributedNotificationCenter.defaultCenter removeObserver:ui];
        ui.window.delegate = nil;
        [ui.window close];
        ui = nil;
        retainUTF8(nil);
    }
}
