#import "LTLoadingTimePickerViewController.h"
#import "LTTraitCompat.h"
#import "LTTheme.h"
#import "LTThemedTableView.h"
#import "S6Settings.h"

@interface LTLoadingTimePickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *secondOptions;
@property (nonatomic, strong) NSArray *labels;
@end

@implementation LTLoadingTimePickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        [(id)self setValue:[NSNumber numberWithInteger:0] forKey:@"edgesForExtendedLayout"];
    }
    self.title = @"Loading Time";
    self.view.backgroundColor = [LTTheme groupedBackground];
    self.secondOptions = [NSArray arrayWithObjects:@3, @5, @10, @20, @0, nil];
    self.labels = [NSArray arrayWithObjects:@"Ultrafast (3s)", @"Fast (5s)", @"Normal (10s)", @"Slow (20s)", @"Molasses (whole song)", nil];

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

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.labels.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"How much of a song to buffer before it starts.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellId = @"LTLoadingTimeCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:CellId];
        cell.textLabel.font = [UIFont systemFontOfSize:16];
    }
    cell.textLabel.textColor = [LTTheme text];
    NSInteger row = indexPath.row;
    cell.textLabel.text = (row < (NSInteger)self.labels.count) ? [self.labels objectAtIndex:row] : @"";
    NSInteger val = (row < (NSInteger)self.secondOptions.count) ? [[self.secondOptions objectAtIndex:row] integerValue] : 10;
    NSInteger current = [S6Settings streamBufferSeconds];
    cell.accessoryType = (val == current) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger row = indexPath.row;
    if (row < 0 || row >= (NSInteger)self.secondOptions.count) return;
    NSInteger secs = [[self.secondOptions objectAtIndex:row] integerValue];
    [S6Settings setStreamBufferSeconds:secs];
    [tableView reloadData];
}

@end
