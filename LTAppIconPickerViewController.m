#import "LTAppIconPickerViewController.h"
#import "LTTraitCompat.h"
#import "LTAppIcon.h"
#import "LTTheme.h"
#import "LTThemedTableView.h"

@interface LTAppIconPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *names;
@property (nonatomic, strong) NSArray *labels;
@end

@implementation LTAppIconPickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        [(id)self setValue:[NSNumber numberWithInteger:0] forKey:@"edgesForExtendedLayout"];
    }
    self.title = @"App Icon";
    self.view.backgroundColor = [LTTheme groupedBackground];
    // nil name means primary/classic
    self.names = [NSArray arrayWithObjects:[NSNull null], [LTAppIcon roundedIconName] ?: @"Icon7", [LTAppIcon modernIconName] ?: @"Icon11", nil];
    self.labels = [NSArray arrayWithObjects:@"Classic", @"Rounded", @"Modern", nil];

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

- (NSString *)currentName {
    NSString *n = [LTAppIcon currentIconName];
    return n.length ? n : (NSString *)nil;
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.labels.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellId = @"LTAppIconCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:CellId];
        cell.textLabel.font = [UIFont systemFontOfSize:16];
    }
    cell.textLabel.textColor = [LTTheme text];
    NSInteger row = indexPath.row;
    cell.textLabel.text = (row < (NSInteger)self.labels.count) ? [self.labels objectAtIndex:row] : @"";
    id nameObj = (row < (NSInteger)self.names.count) ? [self.names objectAtIndex:row] : [NSNull null];
    NSString *name = [nameObj isKindOfClass:[NSString class]] ? (NSString *)nameObj : nil;
    NSString *current = [self currentName];
    BOOL selected = (name.length == 0 && current.length == 0) || (name.length && [name isEqualToString:current]);
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger row = indexPath.row;
    if (row < 0 || row >= (NSInteger)self.names.count) return;
    id nameObj = [self.names objectAtIndex:row];
    NSString *name = [nameObj isKindOfClass:[NSString class]] ? (NSString *)nameObj : nil;
    [LTAppIcon applyIconNamed:name];
    [tableView reloadData];
}

@end
