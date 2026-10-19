#import <UIKit/UIKit.h>

// A table view that adopts the modern rounded-card look when a modern theme is
// selected, and stays exactly as the app has always looked when the theme is
// Native.
//
// The card treatment is done here rather than per screen because the look has
// to be identical everywhere, and because the cell geometry is not something a
// cell can do on its own: a rounded card is a background inset from the cell's
// edges, and UITableView lays cells out edge to edge.
//
// Only the visible cells are touched, and only on layout, so scrolling costs
// the same as before.
@interface LTThemedTableView : UITableView

@end
