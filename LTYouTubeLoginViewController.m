#import "LTYouTubeLoginViewController.h"
#import <QuartzCore/QuartzCore.h>
#import "LTYouTubeAuth.h"
#import "LTTheme.h"
#import "LTLog.h"
#import "qrcodegen/qrcodegen.h"
@interface LTYouTubeLoginViewController ()
@property (nonatomic,strong) UILabel *statusLabel; @property (nonatomic,strong) UILabel *codeLabel; @property (nonatomic,strong) UIImageView *qrView; @property (nonatomic,strong) UIButton *retryButton; @property (nonatomic,strong) NSTimer *pollTimer; @property (nonatomic,assign) BOOL finished;
@end
@implementation LTYouTubeLoginViewController
- (void)dealloc { [_pollTimer invalidate]; _pollTimer = nil; }
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor=[LTTheme background]; self.title=@"YouTube Sign In";
    CGFloat w=self.view.bounds.size.width,h=self.view.bounds.size.height; BOOL shortScreen=(h<520); CGFloat top=shortScreen?8:20;
    UILabel *intro=[[UILabel alloc] initWithFrame:CGRectMake(16,top,w-32,shortScreen?52:64)];
    intro.text=@"Scan the code with another device, or open youtube.com/activate and enter the code below.";
    intro.numberOfLines=0; intro.font=[UIFont systemFontOfSize:shortScreen?12:14]; intro.textColor=[LTTheme text]; intro.backgroundColor=[UIColor clearColor]; [self.view addSubview:intro];
    CGFloat qrSize=shortScreen?190:(h<600?210:240), qrTop=top+(shortScreen?54:66);
    UIView *frame=[[UIView alloc] initWithFrame:CGRectMake((w-qrSize)/2,qrTop,qrSize,qrSize)]; frame.backgroundColor=[UIColor whiteColor]; frame.layer.cornerRadius=6.0; [self.view addSubview:frame];
    self.qrView=[[UIImageView alloc] initWithFrame:CGRectMake(6,6,qrSize-12,qrSize-12)]; self.qrView.contentMode=UIViewContentModeScaleAspectFit; [frame addSubview:self.qrView];
    CGFloat codeTop=qrTop+qrSize+8;
    self.codeLabel=[[UILabel alloc] initWithFrame:CGRectMake(16,codeTop,w-32,40)]; self.codeLabel.text=@"…"; self.codeLabel.textAlignment=NSTextAlignmentCenter; self.codeLabel.font=[UIFont boldSystemFontOfSize:shortScreen?22:28]; self.codeLabel.textColor=[LTTheme text]; self.codeLabel.backgroundColor=[UIColor clearColor]; [self.view addSubview:self.codeLabel];
    self.statusLabel=[[UILabel alloc] initWithFrame:CGRectMake(16,codeTop+42,w-32,shortScreen?34:44)]; self.statusLabel.text=@"Requesting a code…"; self.statusLabel.numberOfLines=0; self.statusLabel.textAlignment=NSTextAlignmentCenter; self.statusLabel.font=[UIFont systemFontOfSize:shortScreen?12:14]; self.statusLabel.textColor=[LTTheme secondaryText]; self.statusLabel.backgroundColor=[UIColor clearColor]; [self.view addSubview:self.statusLabel];
    CGFloat buttonH=40, buttonTop=h-(shortScreen?96:130);
    self.retryButton=[UIButton buttonWithType:UIButtonTypeRoundedRect]; self.retryButton.frame=CGRectMake(16,buttonTop-(buttonH+10),w-32,buttonH); [self.retryButton setTitle:@"Get a new code" forState:UIControlStateNormal]; [self.retryButton addTarget:self action:@selector(newCodeTapped) forControlEvents:UIControlEventTouchUpInside]; self.retryButton.hidden=YES; [self.view addSubview:self.retryButton];
    UIButton *cancel=[UIButton buttonWithType:UIButtonTypeRoundedRect]; cancel.frame=CGRectMake(16,buttonTop,w-32,buttonH); [cancel setTitle:@"Cancel" forState:UIControlStateNormal]; [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:cancel];
    [self newCodeTapped];
}
- (void)newCodeTapped {
    [self.pollTimer invalidate]; self.pollTimer=nil; self.finished=NO; self.retryButton.hidden=YES; self.codeLabel.text=@"…"; self.qrView.image=nil; self.statusLabel.text=@"Requesting a code…";
    __unsafe_unretained LTYouTubeLoginViewController *ws=self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0), ^{
        NSString *code=[LTYouTubeAuth beginDeviceFlow];
        dispatch_async(dispatch_get_main_queue(), ^{ LTYouTubeLoginViewController *s=ws; if(!s||s.finished) return;
            if(!code.length){ s.statusLabel.text=@"Could not reach YouTube. Check your connection and try again."; s.retryButton.hidden=NO; return; }
            s.codeLabel.text=code; s.statusLabel.text=@"Waiting for confirmation…";
            s.qrView.image=[s qrImageForString:[NSString stringWithFormat:@"%@?user_code=%@", [LTYouTubeAuth verificationURL], code]];
            s.pollTimer=[NSTimer scheduledTimerWithTimeInterval:[LTYouTubeAuth pollInterval] target:s selector:@selector(poll) userInfo:nil repeats:YES];
        });
    });
}
- (void)poll { if(self.finished) return; __unsafe_unretained LTYouTubeLoginViewController *ws=self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0), ^{ NSInteger r=[LTYouTubeAuth pollDeviceFlow];
        dispatch_async(dispatch_get_main_queue(), ^{ LTYouTubeLoginViewController *s=ws; if(!s||s.finished) return;
            if(r==1){ s.finished=YES; [s.pollTimer invalidate]; s.pollTimer=nil; UIAlertView *a=[[UIAlertView alloc] initWithTitle:@"Signed In" message:@"YouTube playback will now use your account." delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil]; [a show]; [s cancelTapped]; }
            else if(r<0){ s.finished=YES; [s.pollTimer invalidate]; s.pollTimer=nil; s.statusLabel.text=@"The code expired or was declined. Get a new one."; s.retryButton.hidden=NO; }
        });
    });
}
- (void)cancelTapped { [self.pollTimer invalidate]; self.pollTimer=nil; self.finished=YES; if([self respondsToSelector:@selector(dismissViewControllerAnimated:completion:)]) [self dismissViewControllerAnimated:YES completion:nil]; else [self dismissModalViewControllerAnimated:YES]; }
- (UIImage *)qrImageForString:(NSString *)str {
    if(!str.length) return nil; const char *text=[str UTF8String]; if(!text) return nil;
    uint8_t temp[qrcodegen_BUFFER_LEN_FOR_VERSION(20)]; uint8_t qr[qrcodegen_BUFFER_LEN_FOR_VERSION(20)];
    if(!qrcodegen_encodeText(text,temp,qr,qrcodegen_Ecc_MEDIUM,1,20,qrcodegen_Mask_AUTO,true)) return nil;
    int modules=qrcodegen_getSize(qr); const NSInteger quiet=4; NSInteger total=modules+quiet*2; NSInteger scale=(NSInteger)ceilf(240.0f/(CGFloat)total); if(scale<1) scale=1; NSUInteger pixels=(NSUInteger)(total*scale);
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceGray(); CGContextRef ctx=CGBitmapContextCreate(NULL,pixels,pixels,8,pixels,cs,kCGImageAlphaNone); CGColorSpaceRelease(cs); if(!ctx) return nil;
    CGContextSetGrayFillColor(ctx,1.0f,1.0f); CGContextFillRect(ctx,CGRectMake(0,0,pixels,pixels)); CGContextSetGrayFillColor(ctx,0.0f,1.0f);
    for(int y=0;y<modules;y++) for(int x=0;x<modules;x++) if(qrcodegen_getModule(qr,x,y)) CGContextFillRect(ctx,CGRectMake((CGFloat)((x+quiet)*scale),(CGFloat)((y+quiet)*scale),(CGFloat)scale,(CGFloat)scale));
    CGImageRef cg=CGBitmapContextCreateImage(ctx); CGContextRelease(ctx); if(!cg) return nil; UIImage *img=[UIImage imageWithCGImage:cg]; CGImageRelease(cg); return img;
}
@end
