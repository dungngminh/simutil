/// OS family used to filter devices and plugins.
enum DeviceOs {
  /// Android emulators and hardware.
  android,

  /// Apple platforms (iPhone, iPad, Watch, TV, vision, Mac).
  ios,

  /// HarmonyOS emulators and hardware.
  harmony;

  /// Short UI label (`Android` / `iOS` / `HarmonyOS`).
  String get label {
    switch (this) {
      case DeviceOs.android:
        return 'Android';
      case DeviceOs.ios:
        return 'iOS';
      case DeviceOs.harmony:
        return 'HarmonyOS';
    }
  }
}
