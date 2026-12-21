/// Picture-in-picture is only used by the web app (`web/pip.js`).
class PipService {
  PipService._();

  static bool get isSupported => false;
  static void arm(String? streamId) {}
  static bool start(String? streamId) => false;
  static void stop() {}
}
