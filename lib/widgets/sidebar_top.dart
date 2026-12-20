/// How the top of the sidebar and the drawer is laid out (WEBSPACE-021):
/// the logo over the webspace selector, or the logo, the selector and the
/// sidebar's buttons in one row.
enum SidebarTop {
  stacked,
  oneRow;

  /// On a phone or a tablet the sidebar's top is one row, and the drawer's
  /// while the screen is landscape, where height is short; on a desktop
  /// either is one row while its Experimental switch is on (DEVTOOLS-011).
  static SidebarTop of({
    required bool desktop,
    required bool sidebar,
    required bool landscape,
    required bool oneRowSwitch,
  }) {
    final oneRow = desktop ? oneRowSwitch : sidebar || landscape;
    return oneRow ? SidebarTop.oneRow : SidebarTop.stacked;
  }
}
