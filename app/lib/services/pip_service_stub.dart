/// Picture-in-picture is only used by the web app (`web/pip.js`).
class PipService {
  PipService._();

  static bool get isSupported => false;
  static void arm(List<String> ids) {}
  static bool start(List<String> ids) => false;
  static void stop() {}
}
