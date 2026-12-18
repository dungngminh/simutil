/// Thrown by `DeviceService.getSimulators` / `getPhysicalDevices` when the
/// platform tool is installed but listing failed (a non-zero exit, a
/// timeout, unreadable output). Callers can tell it from an empty list,
/// which means there are no devices, and keep what they showed before.
class DeviceListException implements Exception {
  /// Creates an exception with the tool's own [message].
  const DeviceListException(this.message);

  /// Why listing failed, as the platform tool reported it.
  final String message;

  @override
  String toString() => message;
}
