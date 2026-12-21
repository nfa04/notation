/// (a browser shows no battery files)
Future<({int percent, bool charging})?> linuxBattery() async => null;

Future<bool?> desktopOnMains() async => null;
bool? onMainsFromWindows(int acLineStatus, int batteryFlag) => null;
bool? onMainsFromMac(String providing) => null;
