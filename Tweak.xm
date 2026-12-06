#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Global UI references
static UIButton *gFloatingMenuToggleBtn = nil;
static UIView *gMainMenuView = nil;
static UIView *gWASDContainerView = nil;
static UIButton *gADSpamFloatingBtn = nil;

// State flags
static BOOL gIsMenuOpen = NO;
static BOOL gIsWASDEnabled = NO;
static BOOL gIsADSpamBtnVisible = NO;
static BOOL gIsADSpamming = NO;
static BOOL gSpamToggleAD = NO; // NO = 'A', YES = 'D'

// High-frequency timer for no-delay A/D spam
static dispatch_source_t gADSpamTimer = nil;

// Icon URL provided by user
static NSString *const kMenuIconURL = @"https://upload.wikimedia.org/wikipedia/commons/f/fb/Minecraft-creeper-face.jpg?utm_source=commons.wikimedia.org&utm_campaign=index&utm_content=original";

#pragma mark - Helper: Get Active KeyWindow

static UIWindow *GetActiveKeyWindow(void) {
    UIWindow *foundWindow = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *windowScene = (UIWindowScene *)scene;
                for (UIWindow *window in windowScene.windows) {
                    if (window.isKeyWindow) {
                        return window;
                    }
                    if (!foundWindow && !window.hidden) {
                        foundWindow = window;
                    }
                }
            }
        }
    }
    if (!foundWindow) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        foundWindow = [UIApplication sharedApplication].keyWindow;
        if (!foundWindow) {
            foundWindow = [UIApplication sharedApplication].windows.firstObject;
        }
#pragma clang diagnostic pop
    }
    return foundWindow;
}

#pragma mark - Helper: Hardware / UIKit Key Input Simulation (W, A, S, D)

// KeyCode mapping (HID Usage Page 0x07)
// W = 0x1A (26), A = 0x04 (4), S = 0x16 (22), D = 0x07 (7)
static void SendKeyPressEvent(NSString *character, NSInteger hidKeyCode, BOOL isKeyDown) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = GetActiveKeyWindow();
        if (!window) return;

        // 1. If a UITextInput responder is focused, insert text on keyDown
        if (isKeyDown) {
            UIResponder *firstResponder = nil;
            SEL currentFirstResponderSel = NSSelectorFromString(@"firstResponder");
            if ([window respondsToSelector:currentFirstResponderSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                firstResponder = [window performSelector:currentFirstResponderSel];
#pragma clang diagnostic pop
            }
            if ([firstResponder conformsToProtocol:@protocol(UITextInput)]) {
                [(id<UITextInput>)firstResponder insertText:character];
            }
        }

        // 2. Dispatch UIPressesEvent / UIPress for game engines (Unity, Unreal, SDL, WebView, UIKit)
        if (@available(iOS 13.4, *)) {
            @try {
                Class uiPressClass = NSClassFromString(@"UIPress");
                Class uiKeyClass = NSClassFromString(@"UIKey");
                if (uiPressClass && uiKeyClass) {
                    id press = [[uiPressClass alloc] init];
                    id key = [[uiKeyClass alloc] init];
                    
                    [key setValue:character forKey:@"_characters"];
                    [key setValue:character forKey:@"_charactersIgnoringModifiers"];
                    [key setValue:@(hidKeyCode) forKey:@"_keyCode"];
                    
                    [press setValue:key forKey:@"_key"];
                    [press setValue:@(isKeyDown ? UIPressPhaseBegan : UIPressPhaseEnded) forKey:@"_phase"];
                    [press setValue:@(1.0) forKey:@"_force"];
                    [press setValue:@([[NSProcessInfo processInfo] systemUptime]) forKey:@"_timestamp"];
                    [press setValue:window forKey:@"_window"];

                    NSSet *pressesSet = [NSSet setWithObject:press];
                    UIEvent *event = [[UIEvent alloc] init];
                    
                    UIResponder *target = window;
                    SEL firstResponderSel = NSSelectorFromString(@"firstResponder");
                    if ([window respondsToSelector:firstResponderSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                        UIResponder *fr = [window performSelector:firstResponderSel];
#pragma clang diagnostic pop
                        if (fr) target = fr;
                    }

                    if (isKeyDown) {
                        [target pressesBegan:pressesSet withEvent:(UIPressesEvent *)event];
                    } else {
                        [target pressesEnded:pressesSet withEvent:(UIPressesEvent *)event];
                    }
                }
            } @catch (NSException *exception) {
                // Fallback silently
            }
        }

        // 3. Post NSNotification for custom bridges
        [[NSNotificationCenter defaultCenter] postNotificationName:@"CustomDylibVirtualKeyEvent"
                                                            object:nil
                                                          userInfo:@{
                                                              @"key": character,
                                                              @"hidCode": @(hidKeyCode),
                                                              @"isDown": @(isKeyDown)
                                                          }];
    });
}

static void TriggerTapKey(NSString *character, NSInteger hidKeyCode) {
    SendKeyPressEvent(character, hidKeyCode, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        SendKeyPressEvent(character, hidKeyCode, NO);
    });
}

#pragma mark - Controller Object for UI Actions & Gestures

@interface ModMenuController : NSObject
+ (instancetype)sharedInstance;
- (void)setupUI;
- (void)toggleMainMenu;
- (void)handlePanGesture:(UIPanGestureRecognizer *)pan;
- (void)onWASDSwitchChanged:(UISwitch *)sender;
- (void)onADSpamBtnSwitchChanged:(UISwitch *)sender;
- (void)toggleADSpamExecution;
- (void)onVirtualKeyDown:(UIButton *)sender;
- (void)onVirtualKeyUp:(UIButton *)sender;
@end

@implementation ModMenuController

+ (instancetype)sharedInstance {
    static ModMenuController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ModMenuController alloc] init];
    });
    return instance;
}

- (void)setupUI {
    UIWindow *window = GetActiveKeyWindow();
    if (!window) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self setupUI];
        });
        return;
    }

    if (gFloatingMenuToggleBtn != nil) return;

    CGRect screenBounds = window.bounds;

    // 1. Floating Menu Toggle Button (Creeper Icon URL)
    gFloatingMenuToggleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    gFloatingMenuToggleBtn.frame = CGRectMake(20, 100, 52, 52);
    gFloatingMenuToggleBtn.layer.cornerRadius = 26.0;
    gFloatingMenuToggleBtn.clipsToBounds = YES;
    gFloatingMenuToggleBtn.layer.borderWidth = 2.0;
    gFloatingMenuToggleBtn.layer.borderColor = [UIColor colorWithRed:0.2 green:0.85 blue:0.3 alpha:1.0].CGColor;
    gFloatingMenuToggleBtn.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
    [gFloatingMenuToggleBtn setTitle:@"MENU" forState:UIControlStateNormal];
    gFloatingMenuToggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [gFloatingMenuToggleBtn addTarget:self action:@selector(toggleMainMenu) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *menuBtnPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanGesture:)];
    [gFloatingMenuToggleBtn addGestureRecognizer:menuBtnPan];
    [window addSubview:gFloatingMenuToggleBtn];

    // Async load Creeper icon from URL
    NSURL *url = [NSURL URLWithString:kMenuIconURL];
    if (url) {
        NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (data && !error) {
                UIImage *img = [UIImage imageWithData:data];
                if (img) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [gFloatingMenuToggleBtn setImage:img forState:UIControlStateNormal];
                        [gFloatingMenuToggleBtn setTitle:@"" forState:UIControlStateNormal];
                        gFloatingMenuToggleBtn.imageView.contentMode = UIViewContentModeScaleAspectFill;
                    });
                }
            }
        }];
        [task resume];
    }

    // 2. Main Menu Panel
    CGFloat menuW = 280;
    CGFloat menuH = 190;
    gMainMenuView = [[UIView alloc] initWithFrame:CGRectMake((screenBounds.size.width - menuW) / 2.0,
                                                             (screenBounds.size.height - menuH) / 2.0,
                                                             menuW, menuH)];
    gMainMenuView.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.12 alpha:0.94];
    gMainMenuView.layer.cornerRadius = 16.0;
    gMainMenuView.layer.borderWidth = 1.5;
    gMainMenuView.layer.borderColor = [UIColor colorWithRed:0.25 green:0.85 blue:0.35 alpha:0.85].CGColor;
    gMainMenuView.hidden = YES;

    UIPanGestureRecognizer *menuPanelPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanGesture:)];
    [gMainMenuView addGestureRecognizer:menuPanelPan];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, menuW - 60, 28)];
    titleLabel.text = @"MOD MENU CONTROL";
    titleLabel.textColor = [UIColor colorWithRed:0.3 green:0.95 blue:0.4 alpha:1.0];
    titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [gMainMenuView addSubview:titleLabel];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(menuW - 42, 10, 30, 30);
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [closeBtn addTarget:self action:@selector(toggleMainMenu) forControlEvents:UIControlEventTouchUpInside];
    [gMainMenuView addSubview:closeBtn];

    UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(12, 46, menuW - 24, 1)];
    divider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
    [gMainMenuView addSubview:divider];

    // Row 1: Toggle 4 WASD Buttons
    UILabel *wasdLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 62, 185, 36)];
    wasdLabel.text = @"Tạo 4 nút W A S D";
    wasdLabel.textColor = [UIColor whiteColor];
    wasdLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [gMainMenuView addSubview:wasdLabel];

    UISwitch *wasdSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(menuW - 68, 64, 51, 31)];
    wasdSwitch.onTintColor = [UIColor colorWithRed:0.2 green:0.85 blue:0.35 alpha:1.0];
    [wasdSwitch addTarget:self action:@selector(onWASDSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [gMainMenuView addSubview:wasdSwitch];

    // Row 2: Toggle Floating A/D Spam Button
    UILabel *spamLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 118, 185, 44)];
    spamLabel.text = @"Nút spam A/D liên tục\n(Di chuyển được - No delay)";
    spamLabel.numberOfLines = 2;
    spamLabel.textColor = [UIColor whiteColor];
    spamLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [gMainMenuView addSubview:spamLabel];

    UISwitch *spamBtnSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(menuW - 68, 124, 51, 31)];
    spamBtnSwitch.onTintColor = [UIColor colorWithRed:0.2 green:0.85 blue:0.35 alpha:1.0];
    [spamBtnSwitch addTarget:self action:@selector(onADSpamBtnSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [gMainMenuView addSubview:spamBtnSwitch];

    [window addSubview:gMainMenuView];

    // 3. Build 4 WASD Buttons Container
    [self buildWASDClusterInWindow:window];

    // 4. Build Draggable A/D Spam Toggle Button
    [self buildADSpamFloatingButtonInWindow:window];
}

- (void)buildWASDClusterInWindow:(UIWindow *)window {
    CGFloat btnSize = 54.0;
    CGFloat gap = 6.0;
    CGFloat containerW = btnSize * 3 + gap * 2;
    CGFloat containerH = btnSize * 2 + gap + 24;

    gWASDContainerView = [[UIView alloc] initWithFrame:CGRectMake(30, window.bounds.size.height - containerH - 40, containerW, containerH)];
    gWASDContainerView.backgroundColor = [UIColor clearColor];
    gWASDContainerView.hidden = YES;

    UILabel *dragHandle = [[UILabel alloc] initWithFrame:CGRectMake(btnSize + gap, 0, btnSize, 20)];
    dragHandle.text = @"⠿ WASD";
    dragHandle.textAlignment = NSTextAlignmentCenter;
    dragHandle.font = [UIFont boldSystemFontOfSize:10];
    dragHandle.textColor = [UIColor colorWithWhite:1.0 alpha:0.8];
    dragHandle.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.6];
    dragHandle.layer.cornerRadius = 6;
    dragHandle.clipsToBounds = YES;
    [gWASDContainerView addSubview:dragHandle];

    UIPanGestureRecognizer *wasdPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanGesture:)];
    [gWASDContainerView addGestureRecognizer:wasdPan];

    NSArray *keys = @[
        @{@"title": @"W", @"tag": @1, @"x": @(btnSize + gap),       @"y": @(24.0)},
        @{@"title": @"A", @"tag": @2, @"x": @(0.0),                 @"y": @(24.0 + btnSize + gap)},
        @{@"title": @"S", @"tag": @3, @"x": @(btnSize + gap),       @"y": @(24.0 + btnSize + gap)},
        @{@"title": @"D", @"tag": @4, @"x": @((btnSize + gap) * 2), @"y": @(24.0 + btnSize + gap)}
    ];

    for (NSDictionary *info in keys) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake([info[@"x"] floatValue], [info[@"y"] floatValue], btnSize, btnSize);
        btn.tag = [info[@"tag"] integerValue];
        [btn setTitle:info[@"title"] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:20];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.75];
        btn.layer.cornerRadius = 12.0;
        btn.layer.borderWidth = 1.5;
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;

        [btn addTarget:self action:@selector(onVirtualKeyDown:) forControlEvents:UIControlEventTouchDown];
        [btn addTarget:self action:@selector(onVirtualKeyUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

        [gWASDContainerView addSubview:btn];
    }

    [window addSubview:gWASDContainerView];
}

- (void)buildADSpamFloatingButtonInWindow:(UIWindow *)window {
    gADSpamFloatingBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    gADSpamFloatingBtn.frame = CGRectMake(window.bounds.size.width - 110, 120, 84, 44);
    gADSpamFloatingBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.15 blue:0.18 alpha:0.88];
    gADSpamFloatingBtn.layer.cornerRadius = 22.0;
    gADSpamFloatingBtn.layer.borderWidth = 2.0;
    gADSpamFloatingBtn.layer.borderColor = [UIColor systemRedColor].CGColor;
    [gADSpamFloatingBtn setTitle:@"A/D: OFF" forState:UIControlStateNormal];
    [gADSpamFloatingBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gADSpamFloatingBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    gADSpamFloatingBtn.hidden = YES;

    [gADSpamFloatingBtn addTarget:self action:@selector(toggleADSpamExecution) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *spamPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanGesture:)];
    [gADSpamFloatingBtn addGestureRecognizer:spamPan];

    [window addSubview:gADSpamFloatingBtn];
}

#pragma mark - Actions & Logic

- (void)toggleMainMenu {
    gIsMenuOpen = !gIsMenuOpen;
    gMainMenuView.hidden = !gIsMenuOpen;
    if (gIsMenuOpen) {
        [gMainMenuView.superview bringSubviewToFront:gMainMenuView];
    }
}

- (void)handlePanGesture:(UIPanGestureRecognizer *)pan {
    UIView *targetView = pan.view;
    if (!targetView || !targetView.superview) return;

    CGPoint translation = [pan translationInView:targetView.superview];
    CGPoint newCenter = CGPointMake(targetView.center.x + translation.x, targetView.center.y + translation.y);

    CGFloat halfW = targetView.bounds.size.width / 2.0;
    CGFloat halfH = targetView.bounds.size.height / 2.0;
    CGSize parentSize = targetView.superview.bounds.size;

    newCenter.x = MAX(halfW, MIN(parentSize.width - halfW, newCenter.x));
    newCenter.y = MAX(halfH, MIN(parentSize.height - halfH, newCenter.y));

    targetView.center = newCenter;
    [pan setTranslation:CGPointZero inView:targetView.superview];
}

- (void)onWASDSwitchChanged:(UISwitch *)sender {
    gIsWASDEnabled = sender.isOn;
    gWASDContainerView.hidden = !gIsWASDEnabled;
    if (gIsWASDEnabled) {
        [gWASDContainerView.superview bringSubviewToFront:gWASDContainerView];
    }
}

- (void)onADSpamBtnSwitchChanged:(UISwitch *)sender {
    gIsADSpamBtnVisible = sender.isOn;
    gADSpamFloatingBtn.hidden = !gIsADSpamBtnVisible;

    if (gIsADSpamBtnVisible) {
        [gADSpamFloatingBtn.superview bringSubviewToFront:gADSpamFloatingBtn];
    } else {
        if (gIsADSpamming) {
            [self toggleADSpamExecution];
        }
    }
}

- (void)toggleADSpamExecution {
    gIsADSpamming = !gIsADSpamming;

    if (gIsADSpamming) {
        [gADSpamFloatingBtn setTitle:@"A/D: ON" forState:UIControlStateNormal];
        gADSpamFloatingBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.65 blue:0.25 alpha:0.92];
        gADSpamFloatingBtn.layer.borderColor = [UIColor greenColor].CGColor;

        if (!gADSpamTimer) {
            dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0);
            gADSpamTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
            dispatch_source_set_timer(gADSpamTimer, dispatch_time(DISPATCH_TIME_NOW, 0), 1 * NSEC_PER_MSEC, 0);
            dispatch_source_set_event_handler(gADSpamTimer, ^{
                if (!gIsADSpamming) return;
                if (!gSpamToggleAD) {
                    TriggerTapKey(@"a", 0x04);
                } else {
                    TriggerTapKey(@"d", 0x07);
                }
                gSpamToggleAD = !gSpamToggleAD;
            });
            dispatch_resume(gADSpamTimer);
        }
    } else {
        [gADSpamFloatingBtn setTitle:@"A/D: OFF" forState:UIControlStateNormal];
        gADSpamFloatingBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.15 blue:0.18 alpha:0.88];
        gADSpamFloatingBtn.layer.borderColor = [UIColor systemRedColor].CGColor;

        if (gADSpamTimer) {
            dispatch_source_cancel(gADSpamTimer);
            gADSpamTimer = nil;
        }
        SendKeyPressEvent(@"a", 0x04, NO);
        SendKeyPressEvent(@"d", 0x07, NO);
    }
}

- (void)onVirtualKeyDown:(UIButton *)sender {
    sender.backgroundColor = [UIColor colorWithRed:0.2 green:0.8 blue:0.35 alpha:0.85];
    switch (sender.tag) {
        case 1: SendKeyPressEvent(@"w", 0x1A, YES); break;
        case 2: SendKeyPressEvent(@"a", 0x04, YES); break;
        case 3: SendKeyPressEvent(@"s", 0x16, YES); break;
        case 4: SendKeyPressEvent(@"d", 0x07, YES); break;
    }
}

- (void)onVirtualKeyUp:(UIButton *)sender {
    sender.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.75];
    switch (sender.tag) {
        case 1: SendKeyPressEvent(@"w", 0x1A, NO); break;
        case 2: SendKeyPressEvent(@"a", 0x04, NO); break;
        case 3: SendKeyPressEvent(@"s", 0x16, NO); break;
        case 4: SendKeyPressEvent(@"d", 0x07, NO); break;
    }
}

@end

#pragma mark - Dylib Entry Constructor

__attribute__((constructor))
static void InitializeCreeperModDylib(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[ModMenuController sharedInstance] setupUI];
    });
}
