#import "LTThemePickerViewController.h"
#import "LTTheme.h"
#import "LTThemedTableView.h"

@interface LTThemePickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation LTThemePickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Theme";
    self.view.backgroundColor = [LTTheme groupedBackground];

    self.tableView = [[LTThemedTableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.backgroundColor = [LTTheme groupedBackground];
    [self.view addSubview:self.tableView];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.view.backgroundColor = [LTTheme groupedBackground];
    self.tableView.backgroundColor = [LTTheme groupedBackground];
    [self.tableView reloadData];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 3; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"iPod mode keeps its own appearance and is not affected by this setting.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellId = @"LTThemeCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:CellId];
    }
    cell.textLabel.textColor = [LTTheme text];
    cell.backgroundColor = [LTTheme cellBackground];

    LTThemeStyle theme = (LTThemeStyle)indexPath.row;
    cell.textLabel.text = [LTTheme nameForTheme:theme];
    cell.accessoryType = ([LTTheme currentTheme] == theme)
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LTThemeStyle theme = (LTThemeStyle)indexPath.row;
    if (theme == [LTTheme currentTheme]) return;

    // The notification makes the app rebuild its UI with the new theme. The
    // picker is popped first so it is not part of what gets rebuilt.
    [self.navigationController popViewControllerAnimated:YES];
    [LTTheme setCurrentTheme:theme];
}

@end
