import 'package:flutter/services.dart';

/// Kanał do `WebViewToolsPlugin` (Kotlin): zrzut ekranu strony w podglądzie i zgoda
/// Androida na lokalizację dla tej strony.
class WebViewTools {
  static const MethodChannel _channel = MethodChannel('com.damiannass.remoteapptester/webview');

  /// Zrzut widocznej części WebView (PNG, w razie dużego rozmiaru JPEG); `null`, gdy się nie da.
  static Future<Uint8List?> screenshot(int webViewId) async {
    try {
      return await _channel.invokeMethod<Uint8List>('screenshot', {'id': webViewId});
    } on Object {
      return null;
    }
  }

  /// `true`, gdy Android pozwala na lokalizację (pyta tylko, jeśli jeszcze nie pozwolił).
  static Future<bool> requestLocation() async {
    try {
      return await _channel.invokeMethod<bool>('requestLocation') ?? false;
    } on Object {
      return false;
    }
  }
}
