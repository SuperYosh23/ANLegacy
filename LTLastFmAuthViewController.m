#import "LTLastFmAuthViewController.h"
#import "LTLastFmScrobbler.h"
#import "LTTheme.h"
#import "LTLog.h"

@interface LTLastFmAuthViewController ()
@property (nonatomic, strong) NSURL *authURL;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, strong) UIImageView *qrView;
@end

@implementation LTLastFmAuthViewController

- (instancetype)initWithAuthURL:(NSURL *)url token:(NSString *)token {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _authURL = url;
        _token = token;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [LTTheme background];
    self.title = @"Authorize Last.fm";

    CGFloat w = self.view.bounds.size.width;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(16, 20, w-32, 40)];
    label.text = @"Scan this QR code on another device, or open the URL below, to authorize. Then tap Done.";
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:14];
    label.textColor = [LTTheme text];
    label.backgroundColor = [UIColor clearColor];
    [self.view addSubview:label];

    self.qrView = [[UIImageView alloc] initWithFrame:CGRectMake((w-240)/2, 70, 240, 240)];
    self.qrView.backgroundColor = [UIColor whiteColor];
    [self.view addSubview:self.qrView];
    self.qrView.image = [self qrImageForString:self.authURL.absoluteString];

    UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(16, 320, w-32, 60)];
    tv.text = self.authURL.absoluteString;
    tv.font = [UIFont systemFontOfSize:11];
    tv.editable = NO;
    tv.backgroundColor = [UIColor clearColor];
    tv.textColor = [LTTheme secondaryText];
    [self.view addSubview:tv];

    UIButton *done = [UIButton buttonWithType:UIButtonTypeCustom];
    done.frame = CGRectMake(16, 390, w-32, 44);
    [done setTitle:@"Done" forState:UIControlStateNormal];
    done.backgroundColor = [LTTheme fill];
    [done setTitleColor:[LTTheme text] forState:UIControlStateNormal];
    done.layer.cornerRadius = 6;
    [done addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:done];

    UIButton *open = [UIButton buttonWithType:UIButtonTypeCustom];
    open.frame = CGRectMake(16, 442, w-32, 44);
    [open setTitle:@"Open in Safari" forState:UIControlStateNormal];
    open.backgroundColor = [LTTheme fill];
    [open setTitleColor:[LTTheme text] forState:UIControlStateNormal];
    open.layer.cornerRadius = 6;
    [open addTarget:self action:@selector(openTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:open];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeCustom];
    cancel.frame = CGRectMake(16, 494, w-32, 44);
    [cancel setTitle:@"Cancel" forState:UIControlStateNormal];
    [cancel setTitleColor:[LTTheme secondaryText] forState:UIControlStateNormal];
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:cancel];
}

- (UIImage *)qrImageForString:(NSString *)str {
    if (!str.length) return nil;
    @try {
        NSData *data = [str dataUsingEncoding:NSUTF8StringEncoding];
        CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        if (!filter) return nil;
        [filter setValue:data forKey:@"inputMessage"];
            CIImage *ci = filter.outputImage;
        if (!ci || ci.extent.size.width <= 0) return nil;
        CGFloat scale = 240.0 / ci.extent.size.width;
        CIImage *scaled = [ci imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
        if (!scaled) return nil;
        CIContext *ctx = [CIContext contextWithOptions:nil];
        if (!ctx) return nil;
        CGImageRef cg = [ctx createCGImage:scaled fromRect:scaled.extent];
        if (!cg) return nil;
        UIImage *img = [UIImage imageWithCGImage:cg];
        CGImageRelease(cg);
        return img;
    } @catch (NSException *e) {
        LTLog(@"QR gen failed: %@", e);
        return nil;
    }
}

- (void)doneTapped {
    NSString *token = self.token;
    [self dismissViewControllerAnimated:YES completion:nil];
    if (token.length) {
        [[LTLastFmScrobbler sharedScrobbler] fetchSessionForToken:token completion:^(BOOL ok, NSError *err) {
            if (!ok) {
                UIAlertView *a = [[UIAlertView alloc] initWithTitle:@"Last.fm"
                                                            message:err.localizedDescription ?: @"Failed"
                                                           delegate:nil
                                                  cancelButtonTitle:@"OK"
                                                  otherButtonTitles:nil];
                [a show];
            } else {
                UIAlertView *a = [[UIAlertView alloc] initWithTitle:@"Last.fm"
                                                            message:@"Connected!"
                                                           delegate:nil
                                                  cancelButtonTitle:@"OK"
                                                  otherButtonTitles:nil];
                [a show];
            }
        }];
    }
}

- (void)openTapped {
    if (self.authURL) [[UIApplication sharedApplication] openURL:self.authURL];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
