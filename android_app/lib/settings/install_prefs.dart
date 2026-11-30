import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ustawienie telefonu dla wszystkich projektów: czy nowe wersje instalują się same.
///
/// Domyślnie wyłączone („pytaj”): każda nowa wersja czeka na „Zainstaluj”, a Android
/// pyta o zgodę na instalowanie dopiero wtedy — bez stałego paska na liście projektów.
/// Włączone: projekty z opcją „Instaluj” instalują się bez pytania (potrzebna
/// jednorazowa zgoda Androida, o którą prosi pasek na liście projektów).
class InstallPrefs {
  InstallPrefs._();

  static const _key = 'auto_install_all_projects';
  static final autoInstall = ValueNotifier<bool>(false);

  static Future<void> load() async {
    autoInstall.value = (await SharedPreferences.getInstance()).getBool(_key) ?? false;
  }

  static Future<void> setAutoInstall(bool value) async {
    autoInstall.value = value;
    await (await SharedPreferences.getInstance()).setBool(_key, value);
  }
}
