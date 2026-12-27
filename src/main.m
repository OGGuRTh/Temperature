#import "krw.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <sys/sysctl.h>

// ---------------------------------------------------------------------------
// Dopamine-style appearance (3.x defaults):
//   * dark multi-stop gradient background (black base)
//   * translucent "menu" panels: #3F3F3F at ~45% alpha
//   * corner radius 14, continuous curve, masks to bounds
//   * white text; secondary text white @ 60%
//   * a big rounded "jailbreak" button that expands into a full-screen
//     status + lyrics-log view while the kernel primitive runs.
// The KRW run/stage logic below is unchanged from the stock harness.
// ---------------------------------------------------------------------------

static const CGFloat kUIPadding = 30.0;
static const CGFloat kUICornerRadius = 14.0;
static const CGFloat kActionHeight = 56.0;

@interface TerminusViewController : UIViewController
@property(nonatomic) UIStackView *mainStack;
@property(nonatomic) UIView *runContainer;
@property(nonatomic) UIButton *runButton;
@property(nonatomic) UIActivityIndicatorView *spinner;
@property(nonatomic) UILabel *statusLabel;
@property(nonatomic) UITextView *logView;
@property(nonatomic) UIView *expandedView;
@property(nonatomic) UIImpactFeedbackGenerator *feedback;
@property(nonatomic) NSMutableArray<NSString *> *pendingLogs;
@property(nonatomic) BOOL logFlushPending;
@property(nonatomic) BOOL running;
@property(nonatomic) BOOL expanded;
@property(nonatomic) BOOL autoStarted;
@end

@implementation TerminusViewController

static NSString *SystemValue(const char *name)
{
    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size < 2) {
        return @"?";
    }

    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) {
        return @"?";
    }
    return [NSString stringWithUTF8String:data.bytes] ?: @"?";
}

static UIColor *MenuColor(void)
{
    // Themes.plist default actionMenuColor 723f3f3f (AARRGGBB): 0x3F3F3F @ 0x72.
    return [UIColor colorWithRed:0.247 green:0.247 blue:0.247 alpha:0.447];
}

static UIColor *WindowColorOverlay(void)
{
    // Themes.plist default windowColor 994c4c4c: 0x4C4C4C @ 0x99.
    return [UIColor colorWithWhite:0.298 alpha:0.60];
}

static UIImage *LogoImage(CGFloat size)
{
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(size, size) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect rect = CGRectMake(0, 0, size, size);
        CGRect rounded = CGRectInset(rect, size * 0.05, size * 0.05);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rounded
                                                        cornerRadius:size * 0.22];
        CAGradientLayer *gradient = [CAGradientLayer layer];
        gradient.frame = rounded;
        gradient.colors = @[
            (id)[UIColor colorWithRed:0.10 green:0.22 blue:0.35 alpha:1.0].CGColor,
            (id)[UIColor colorWithRed:0.05 green:0.45 blue:0.42 alpha:1.0].CGColor,
        ];
        gradient.startPoint = CGPointMake(0, 0);
        gradient.endPoint = CGPointMake(1, 1);
        gradient.cornerRadius = rounded.size.width * 0.22;
        UIGraphicsImageRendererContext *ctx = context;
        CGContextSaveGState(ctx.CGContext);
        [path addClip];
        [gradient renderInContext:ctx.CGContext];
        CGContextRestoreGState(ctx.CGContext);

        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:size * 0.52
                                                   weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: UIColor.whiteColor,
        };
        NSAttributedString *glyph = [[NSAttributedString alloc] initWithString:@"T"
                                                                    attributes:attrs];
        CGSize glyphSize = [glyph size];
        [glyph drawAtPoint:CGPointMake((size - glyphSize.width) / 2,
                                       (size - glyphSize.height) / 2)];
    }];
}

- (NSString *)modelTitle
{
    return [NSString stringWithFormat:@"%@ · iOS %@",
        SystemValue("hw.machine"), SystemValue("kern.osversion")];
}

- (NSString *)engineSubtitle
{
    const char *machine = [SystemValue("hw.machine") UTF8String] ?: "";
    NSString *engine = strstr(machine, "iPhone15,4") != NULL
        ? @"AppleH11ANEInterface · H12 carrier" : @"kernel r/w";
    return [NSString stringWithFormat:@"Temperature ANE kernel r/w · %@", engine];
}

#pragma mark - Build

- (void)installGradientBackground
{
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.frame = self.view.bounds;
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.02 green:0.03 blue:0.05 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.05 green:0.09 blue:0.12 alpha:1.0].CGColor,
        (id)UIColor.blackColor.CGColor,
    ];
    gradient.locations = @[@0.0, @0.55, @1.0];
    [self.view.layer insertSublayer:gradient atIndex:0];

    // Translucent panel behind the content stack, mirroring windowColor.
    UIView *overlay = [UIView new];
    overlay.translatesAutoresizingMaskIntoConstraints = NO;
    overlay.backgroundColor = WindowColorOverlay();
    overlay.layer.cornerRadius = kUICornerRadius;
    overlay.layer.cornerCurve = kCACornerCurveContinuous;
    overlay.layer.masksToBounds = YES;
    [self.view addSubview:overlay];
    [NSLayoutConstraint activateConstraints:@[
        [overlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor
                                              constant:kUIPadding],
        [overlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor
                                               constant:-kUIPadding],
        [overlay.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [overlay.heightAnchor constraintEqualToAnchor:self.view.heightAnchor
                                             multiplier:0.62],
    ]];
}

- (void)installHeader
{
    UIStackView *header = [[UIStackView alloc] init];
    header.axis = UILayoutConstraintAxisVertical;
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 6;
    header.translatesAutoresizingMaskIntoConstraints = NO;

    UIImage *logoImage = [UIImage imageNamed:@"Logo"] ?: LogoImage(72);
    UIImageView *logo = [[UIImageView alloc] initWithImage:logoImage];
    logo.translatesAutoresizingMaskIntoConstraints = NO;
    [header addArrangedSubview:logo];
    [NSLayoutConstraint activateConstraints:@[
        [logo.widthAnchor constraintEqualToConstant:72],
        [logo.heightAnchor constraintEqualToConstant:72],
    ]];

    UILabel *title = [UILabel new];
    title.text = @"Temperature";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:34 weight:UIFontWeightSemibold];
    title.textAlignment = NSTextAlignmentCenter;
    [header addArrangedSubview:title];

    UILabel *model = [UILabel new];
    model.attributedText = [[NSAttributedString alloc] initWithString:self.modelTitle
                                                           attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: UIColor.whiteColor,
    }];
    [header addArrangedSubview:model];

    UILabel *engine = [UILabel new];
    engine.text = self.engineSubtitle;
    engine.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    engine.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    engine.textAlignment = NSTextAlignmentCenter;
    [header addArrangedSubview:engine];

    [self.mainStack addArrangedSubview:header];
}

- (void)installAboutCard
{
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = MenuColor();
    card.layer.cornerRadius = kUICornerRadius;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.masksToBounds = YES;
    [card.widthAnchor constraintEqualToAnchor:self.mainStack.widthAnchor].active = YES;

    UIButton *about = [UIButton buttonWithType:UIButtonTypeSystem];
    about.translatesAutoresizingMaskIntoConstraints = NO;
    about.configuration = [UIButtonConfiguration plainButtonConfiguration];
    about.configuration.imagePadding = 10;
    about.configuration.baseForegroundColor = UIColor.whiteColor;
    about.configuration.image = [UIImage systemImageNamed:@"info.circle"
                               withConfiguration:[UIImageSymbolConfiguration
                                   configurationWithPointSize:14 weight:UIImageSymbolWeightMedium]];
    [about setTitle:@"About Temperature" forState:UIControlStateNormal];
    about.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    about.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [about addTarget:self action:@selector(showAbout)
     forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:about];
    [NSLayoutConstraint activateConstraints:@[
        [about.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [about.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [about.topAnchor constraintEqualToAnchor:card.topAnchor],
        [about.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [about.heightAnchor constraintEqualToConstant:kActionHeight],
    ]];

    [self.mainStack addArrangedSubview:card];
}

- (void)installRunButton
{
    self.runContainer = [UIView new];
    self.runContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.runContainer.backgroundColor = MenuColor();
    self.runContainer.layer.cornerRadius = kUICornerRadius;
    self.runContainer.layer.cornerCurve = kCACornerCurveContinuous;
    self.runContainer.layer.masksToBounds = YES;
    [self.runContainer.widthAnchor constraintEqualToAnchor:self.mainStack.widthAnchor].active = YES;

    self.runButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.runButton.configuration = [UIButtonConfiguration plainButtonConfiguration];
    self.runButton.configuration.imagePadding = 10;
    self.runButton.configuration.baseForegroundColor = UIColor.whiteColor;
    self.runButton.configuration.image = [UIImage systemImageNamed:@"lock.open"
                                withConfiguration:[UIImageSymbolConfiguration
                                    configurationWithPointSize:14 weight:UIImageSymbolWeightMedium]];
    self.runButton.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    [self.runButton setTitle:@"Run Tests" forState:UIControlStateNormal];
    [self.runButton addTarget:self action:@selector(runTapped)
             forControlEvents:UIControlEventTouchUpInside];
    [self.runContainer addSubview:self.runButton];
    [NSLayoutConstraint activateConstraints:@[
        [self.runButton.leadingAnchor constraintEqualToAnchor:self.runContainer.leadingAnchor],
        [self.runButton.trailingAnchor constraintEqualToAnchor:self.runContainer.trailingAnchor],
        [self.runButton.topAnchor constraintEqualToAnchor:self.runContainer.topAnchor],
        [self.runButton.bottomAnchor constraintEqualToAnchor:self.runContainer.bottomAnchor],
        [self.runContainer.heightAnchor constraintEqualToConstant:60],
    ]];

    [self.mainStack addArrangedSubview:self.runContainer];
}

- (void)installExpandedView
{
    self.expandedView = [UIView new];
    self.expandedView.translatesAutoresizingMaskIntoConstraints = NO;
    self.expandedView.backgroundColor = [UIColor colorWithRed:0.02 green:0.03
                                                        blue:0.05 alpha:0.96];
    self.expandedView.alpha = 0.0;
    [self.view addSubview:self.expandedView];
    [NSLayoutConstraint activateConstraints:@[
        [self.expandedView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.expandedView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.expandedView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.expandedView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UIStackView *column = [UIStackView new];
    column.axis = UILayoutConstraintAxisVertical;
    column.alignment = UIStackViewAlignmentLeading;
    column.spacing = 8;
    column.translatesAutoresizingMaskIntoConstraints = NO;

    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    self.spinner.hidesWhenStopped = YES;
    [column addArrangedSubview:self.spinner];

    self.statusLabel = [UILabel new];
    self.statusLabel.text = @"Initializing";
    self.statusLabel.textColor = UIColor.whiteColor;
    self.statusLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightRegular];
    [column addArrangedSubview:self.statusLabel];

    self.logView = [UITextView new];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    self.logView.backgroundColor = UIColor.clearColor;
    self.logView.textColor = [UIColor colorWithWhite:1 alpha:0.7];
    self.logView.font = [UIFont systemFontOfSize:12 weight:UIFontWeightLight];
    self.logView.editable = NO;
    self.logView.alwaysBounceVertical = YES;
    [self.expandedView addSubview:column];
    [self.expandedView addSubview:self.logView];
    UILayoutGuide *safe = self.expandedView.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [column.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [column.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [column.topAnchor constraintEqualToAnchor:safe.topAnchor constant:18],
        [self.logView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [self.logView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [self.logView.topAnchor constraintEqualToAnchor:column.bottomAnchor constant:12],
        [self.logView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-24],
    ]];
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.view.backgroundColor = UIColor.blackColor;

    // Background/panel behind the content stack.
    [self installGradientBackground];

    self.mainStack = [UIStackView new];
    self.mainStack.axis = UILayoutConstraintAxisVertical;
    self.mainStack.alignment = UIStackViewAlignmentFill;
    self.mainStack.spacing = 16;
    self.mainStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.mainStack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.mainStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor
                                                     constant:kUIPadding],
        [self.mainStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor
                                                      constant:-kUIPadding],
        [self.mainStack.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    ]];

    self.pendingLogs = [NSMutableArray array];
    self.feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    [self installHeader];
    [self installAboutCard];
    [self installRunButton];
    [self installExpandedView];
}

#pragma mark - Log plumbing

- (void)appendStage:(NSString *)title
{
    [self setStatus:[NSString stringWithFormat:@"== %@ ==", title]];
    [self append:title];
}

- (void)setStatus:(NSString *)status
{
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusLabel.text = status;
    });
}

- (void)appendNow:(NSString *)line
{
    self.logView.text = [self.logView.text stringByAppendingFormat:@"%@\n", line];
    [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length, 0)];
}

- (void)flushLogs
{
    if (!self.pendingLogs.count) return;
    [self appendNow:[self.pendingLogs componentsJoinedByString:@"\n"]];
    [self.pendingLogs removeAllObjects];
}

- (void)appendLog:(NSString *)line
{
    if (!line.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.pendingLogs addObject:line];
        if (self.logFlushPending) return;
        self.logFlushPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            self.logFlushPending = NO;
            [self flushLogs];
        });
    });
}

- (void)append:(NSString *)line
{
    if (!line.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self flushLogs];
        [self appendNow:line];
    });
}

- (void)setRunTitle:(NSString *)title
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.runButton setTitle:title forState:UIControlStateNormal];
    });
}

- (void)finish:(int)status
{
    dispatch_async(dispatch_get_main_queue(), ^{
        self.running = NO;
        self.runButton.enabled = status != KRWStatusOK;
        [self.runButton setTitle:status == KRWStatusOK ? @"Passed" : @"Try Again"
                        forState:UIControlStateNormal];
        [self collapse];
    });
}

#pragma mark - Expand / collapse

- (void)runTapped
{
    krw_log_block_t logger = ^(NSString *line) {
        [self appendLog:line];
    };
    [self launchWithLogger:logger];
}

- (void)launchWithLogger:(krw_log_block_t)logger
{
    if (self.running) return;
    self.running = YES;
    [self.feedback impactOccurred];
    [self expand];
    [self setRunTitle:@"INITIALIZING"];
    [self.statusLabel setText:@"Initializing"];
    [self.logView setText:@""];
    [self.spinner startAnimating];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self runCoreWithLogger:logger];
    });
}

- (void)expand
{
    if (self.expanded) return;
    self.expanded = YES;
    self.expandedView.userInteractionEnabled = YES;
    self.mainStack.alpha = 0.0;
    [self.expandedView setAlpha:1.0];
    self.expandedView.transform = CGAffineTransformMakeScale(1.08, 1.08);
    [self setNeedsStatusBarAppearanceUpdate];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.9
          initialSpringVelocity:2.0 options:UIViewAnimationOptionCurveEaseInOut
                      animations:^{
        self.expandedView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)collapse
{
    [self.spinner stopAnimating];
    [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.9
          initialSpringVelocity:2.0 options:UIViewAnimationOptionCurveEaseInOut
                      animations:^{
        self.expandedView.alpha = 0.0;
        self.mainStack.alpha = 1.0;
    } completion:^(BOOL finished) {
        self.expanded = NO;
        self.expandedView.userInteractionEnabled = NO;
        [self setNeedsStatusBarAppearanceUpdate];
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }];
}

#pragma mark - Core run (unchanged semantics from stock harness)

- (void)runCoreWithLogger:(krw_log_block_t)logger
{
    @autoreleasepool {
        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        BOOL kaslrOnly = [arguments containsObject:@"--kaslr-only"];
        BOOL standardProofDuringInit =
            [arguments containsObject:@"--krw-proof"];
        BOOL bulkProofDuringInit =
            [arguments containsObject:@"--fast-bulk-rw-proof"];
        BOOL proofDuringInit = standardProofDuringInit || bulkProofDuringInit;

        [self appendStage:@"1/2  Initialize"];
        [self append:@"Resolving KASLR and preparing the kernel primitive."];

        int status = krw_init(logger);
        if (status == KRWStatusSlideStaged) {
            if (kaslrOnly) {
                [self appendStage:@"Passed"];
                [self append:@"KASLR slide resolved and cached for this boot."];
                [self finish:KRWStatusOK];
                return;
            }
            [self append:@"KASLR slide cached. Continuing initialization."];
            status = krw_init(logger);
        }
        if (status != KRWStatusOK) {
            [self appendStage:@"Failed"];
            [self append:krw_last_error() ?: @"Initialization failed."];
            [self finish:status];
            return;
        }

        NSString *machine = [SystemValue("hw.machine") lowercaseString];
        NSString *build = SystemValue("kern.osversion");
        KRWInfo sessionInfo = krw_info();
        BOOL stableSocket = sessionInfo.primitiveReadSize == sizeof(uint64_t) &&
            sessionInfo.sourceGuardSize == 0;
        NSString *suite = @"kernel I/O conformance";
        if (stableSocket) {
            suite = @"stable socket regression";
        } else if (bulkProofDuringInit) {
            suite = @"bulk regression";
        } else if ([machine isEqualToString:@"iphone19,4"] &&
                   [build isEqualToString:@"24A94425"]) {
            suite = @"libkrw conformance";
        }
        if (stableSocket || !proofDuringInit) {
            [self setRunTitle:@"TESTING"];
            [self appendStage:[NSString stringWithFormat:@"2/2  %@", suite]];
            [self append:stableSocket ?
                @"Checking a kernel read, write, restore, and 128 socket reads." :
                @"Verifying read, write, allocation and exact restore."];
            status = krw_run_probe();
            if (status != KRWStatusOK) {
                NSString *proofError = [krw_last_error() copy];
                if (stableSocket) {
                    int closeStatus = krw_deinit();
                    if (closeStatus != KRWStatusOK) {
                        [self append:[NSString stringWithFormat:
                            @"Cleanup failed: %@", krw_last_error()]];
                    }
                }
                [self appendStage:@"Failed"];
                [self append:proofError ?: @"Conformance failed."];
                [self finish:status];
                return;
            }
        }

        KRWInfo info = krw_info();
        if (stableSocket) {
            status = krw_deinit();
            if (status != KRWStatusOK) {
                [self appendStage:@"Failed"];
                [self append:[NSString stringWithFormat:
                    @"Socket cleanup failed: %@", krw_last_error()]];
                [self finish:status];
                return;
            }
        }
        [self appendStage:@"Passed"];
        [self append:[NSString stringWithFormat:@"%@ passed.", suite]];
        [self append:[NSString stringWithFormat:
            @"Kernel base: %#llx\nKernel slide: %#llx\nCapabilities: %#llx",
            info.kernelBase, info.kernelSlide, info.capabilities]];
        [self finish:KRWStatusOK];
    }
}

- (void)showAbout
{
    NSString *message = [NSString stringWithFormat:
        @"Temperature — ANE kernel read/write primitive for iOS 27.0–27.2.1.\n\n"
        @"Device: %@\nBuild: %@\n\n"
        @"Terminus engine by 0xjohnny, ecc521, forcequitOS, htrowii, weezerOSINT — GPLv3.",
        SystemValue("hw.machine"), SystemValue("kern.osversion")];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Temperature"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (self.autoStarted ||
        ![NSProcessInfo.processInfo.arguments containsObject:@"--auto"]) {
        return;
    }
    self.autoStarted = YES;
    krw_log_block_t logger = ^(NSString *line) {
        [self appendLog:line];
    };
    [self launchWithLogger:logger];
}

#pragma mark - Status bar

- (BOOL)prefersStatusBarHidden
{
    return self.expanded;
}

- (UIStatusBarStyle)preferredStatusBarStyle
{
    return UIStatusBarStyleLightContent;
}

- (BOOL)prefersHomeIndicatorAutoHidden
{
    return self.expanded;
}

@end


@interface TerminusSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end

@implementation TerminusSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)options
{
    (void)session;
    (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;

    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [TerminusViewController new];
    [self.window makeKeyAndVisible];
}

@end


@interface TerminusAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation TerminusAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)options
{
    (void)options;
    application.idleTimerDisabled = YES;
    return YES;
}

@end


int main(int argc, char *argv[])
{
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil,
            NSStringFromClass(TerminusAppDelegate.class));
    }
}
