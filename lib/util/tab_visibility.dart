/// Whether the web tab is out of sight. The periodic sync timers (cloud folder, device sync, inbox polling) skip their turn while it is,
/// and the app-lifecycle "back in front" call (`wake()` of each service) syncs once when the tab shows again. A sync that is already
/// running and the connections of live sessions are not touched. Only the web build sets it (on a phone or desktop the OS suspends
/// timers itself); `main_shell` sets it from the app lifecycle.
class TabVisibility {
  TabVisibility._();

  static bool hidden = false;
}
