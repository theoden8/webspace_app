/// What the platform reports of one webview's life, by the callback.
enum PageEvent {
  viewCreated,
  loadStarted,
  commitVisible,
  loadStopped,

  /// A main-frame load failed.
  loadFailed,
  rendererGone,
  unmounted,
}

/// Where one webview's view is in its life. `PagePhases.on` moves it, one
/// event at a time, and says whether the callback that reported it may act.
enum PagePhase {
  /// The widget, before its platform view exists.
  created,
  attached,
  loading,
  committed,
  loaded,
  failed,

  /// Its renderer died; the host remounts the widget, which builds a new
  /// view.
  gone,
  disposed;

  /// Where [event] moves a view here, or null when the callback that
  /// reported it must not act: one arriving after the renderer died or the
  /// view was disposed reports on a view the site no longer runs in. A view
  /// created starts a new life whatever the last one ended in.
  PagePhase? after(PageEvent event) => switch ((this, event)) {
    (_, PageEvent.viewCreated) => attached,
    (created, _) => null,
    (attached || loading || committed || loaded || failed, final e) =>
      switch (e) {
        PageEvent.viewCreated => attached,
        PageEvent.loadStarted => loading,
        PageEvent.commitVisible => committed,
        PageEvent.loadStopped => loaded,
        PageEvent.loadFailed => failed,
        PageEvent.rendererGone => gone,
        PageEvent.unmounted => disposed,
      },
    (gone, PageEvent.unmounted) => disposed,
    (gone || disposed, _) => null,
  };

  /// Whether a callback may still act on the view here.
  bool get live => switch (this) {
    created || attached || loading || committed || loaded || failed => true,
    gone || disposed => false,
  };
}
