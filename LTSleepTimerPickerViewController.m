#import "LTSleepTimerPickerViewController.h"
#import "LTTraitCompat.h"
#import "LTSleepTimer.h"
#import "LTTheme.h"
#import "LTThemedTableView.h"

@interface LTSleepTimerPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *minuteOptions;
@property (nonatomic, strong) NSArray *labels;
@end

@implementation LTSleepTimerPickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        [(id)self setValue:[NSNumber numberWithInteger:0] forKey:@"edgesForExtendedLayout"];
    }
    self.title = @"Sleep Timer";
    self.view.backgroundColor = [LTTheme groupedBackground];
    self.minuteOptions = [NSArray arrayWithObjects:@0, @15, @30, @45, @60, @90, nil];
    self.labels = [NSArray arrayWithObjects:@"Off", @"15 min", @"30 min", @"45 min", @"60 min", @"90 min", nil];

    self.tableView = [[LTThemedTableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.backgroundColor = [LTTheme groupedBackground];
    [self.view addSubview:self.tableView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (void)traitCollectionDidChange:(id)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.view.backgroundColor = [LTTheme groupedBackground];
    [self.tableView reloadData];
}

- (NSInteger)currentMinutes {
    LTSleepTimer *timer = [LTSleepTimer shared];
    if (![timer isActive]) return 0;
    NSInteger rem = [timer remainingMinutes];
    // Pick the closest configured option (remaining counts down).
    NSInteger best = 0;
    NSInteger bestDiff = NSIntegerMax;
    for (NSNumber *n in self.minuteOptions) {
        NSInteger v = [n integerValue];
        if (v == 0) continue;
        NSInteger diff = rem - v;
        if (diff < 0) diff = -diff;
        if (diff < bestDiff) { bestDiff = diff; best = v; }
    }
    if (rem > 0) return best;
    return 0;
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.labels.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"Playback will pause when the timer runs out.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellId = @"LTSleepTimerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:CellId];
        cell.textLabel.font = [UIFont systemFontOfSize:16];
    }
    cell.textLabel.textColor = [LTTheme text];
    NSInteger row = indexPath.row;
    cell.textLabel.text = (row < (NSInteger)self.labels.count) ? [self.labels objectAtIndex:row] : @"";
    NSInteger val = (row < (NSInteger)self.minuteOptions.count) ? [[self.minuteOptions objectAtIndex:row] integerValue] : 0;
    NSInteger current = [self currentMinutes];
    cell.accessoryType = (val == current) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger row = indexPath.row;
    if (row < 0 || row >= (NSInteger)self.minuteOptions.count) return;
    NSInteger minutes = [[self.minuteOptions objectAtIndex:row] integerValue];
    [[LTSleepTimer shared] startWithMinutes:minutes];
    [tableView reloadData];
}

@end
