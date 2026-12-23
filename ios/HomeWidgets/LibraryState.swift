import Foundation

/// How the Webspace widget lays out folders and sites, as Android's widget
/// does: Automatic in rows while they fit a page, one then two across, else icons.
enum WidgetLayout: String, CaseIterable {
  case auto, grid, list

  var next: WidgetLayout {
    let all = Self.allCases
    return all[(all.firstIndex(of: self)! + 1) % all.count]
  }

  var symbol: String {
    switch self {
    case .auto: return "rectangle.grid.1x2"
    case .grid: return "square.grid.2x2"
    case .list: return "list.bullet"
    }
  }

  var label: String {
    switch self {
    case .auto: return "Automatic"
    case .grid: return "Grid"
    case .list: return "List"
    }
  }
}

enum WidgetForm: Hashable {
  case rows, icons
}

/// Where a page's items go: as icons or rows, how many across and down.
struct Placement: Hashable {
  let form: WidgetForm
  let columns: Int
  let rows: Int
  var per: Int { columns * rows }

  static func of(_ layout: WidgetLayout, count: Int, across: Int, down: Int, rowsDown: Int) -> Placement {
    switch layout {
    case .grid:
      return Placement(form: .icons, columns: across, rows: down)
    case .list:
      return Placement(form: .rows, columns: 1, rows: rowsDown)
    case .auto:
      for columns in 1...2 where count <= columns * rowsDown {
        return Placement(form: .rows, columns: columns, rows: rowsDown)
      }
      return Placement(form: .icons, columns: across, rows: down)
    }
  }
}

/// One page of what a widget shows, since it does not scroll: a page past the
/// last shows the last.
struct Paged<T> {
  let items: [T]
  let page: Int
  let pages: Int

  init(_ all: [T], page: Int, per: Int) {
    pages = max(1, (all.count + per - 1) / per)
    self.page = min(max(0, page), pages - 1)
    items = Array(all.dropFirst(self.page * per).prefix(per))
  }
}

/// Which way the widget's last page turn went.
enum PageTurn: String {
  case forward, back
}

/// What the Webspace widget shows of the library: one state for every
/// Webspace widget, since an intent is not told which widget ran it, changed
/// only by `after`, which each tap's intent runs (HSW-009).
struct LibraryState: Equatable {
  var opened: String? = nil
  /// The folders' page, kept while one is open, so closing returns to it.
  var page = 0
  var openPage = 0
  var layout = WidgetLayout.auto
  /// The last change, if it turned a page: the side the new page comes in
  /// from. None after any other, so a folder opened or closed, or a layout
  /// turned, does not also slide its page in.
  var turn: PageTurn? = nil

  func after(_ action: LibraryAction) -> LibraryState {
    var next = self
    next.turn = nil
    switch action {
    case .open(let space):
      next.opened = space
      next.openPage = 0
    case .close:
      next.opened = nil
      next.openPage = 0
    case .turn(let page, let forward):
      if opened == nil { next.page = max(0, page) } else { next.openPage = max(0, page) }
      next.turn = forward ? .forward : .back
    case .cycleLayout:
      next.layout = layout.next
      if opened == nil { next.page = 0 } else { next.openPage = 0 }
    }
    return next
  }
}

/// A tap on the Webspace widget that changes what it shows. A page turn
/// turns whatever shows, so a stale arrow cannot move the folders' page
/// under an open folder.
enum LibraryAction: Equatable {
  case open(String)
  case close
  case turn(page: Int, forward: Bool)
  case cycleLayout
}
