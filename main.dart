import 'dart:convert';
import 'dart:io' show Platform;
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as fc;
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const DijisaApp());

class DijisaApp extends StatelessWidget {
  const DijisaApp({super.key});
  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF5B6CFF),
          brightness: b,
          cardTheme: CardThemeData(
            elevation: 0,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
        );
    return MaterialApp(
      title: 'Dijisa',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: const Home(),
    );
  }
}

// ---------- Modeller ----------
class Task {
  String title;
  bool done;
  DateTime? due;
  Task(this.title, {this.done = false, this.due});
  Map<String, dynamic> toJson() => {'t': title, 'd': done, 'due': due?.toIso8601String()};
  factory Task.fromJson(Map<String, dynamic> j) =>
      Task(j['t'], done: j['d'], due: j['due'] == null ? null : DateTime.parse(j['due']));
}

class Note {
  String text;
  DateTime created;
  Note(this.text, this.created);
  Map<String, dynamic> toJson() => {'x': text, 'c': created.toIso8601String()};
  factory Note.fromJson(Map<String, dynamic> j) => Note(j['x'], DateTime.parse(j['c']));
}

class Msg {
  final String role;
  final String text;
  final bool error;
  Msg(this.role, this.text, {this.error = false});
}

// ---------- Veri ----------
class Store extends ChangeNotifier {
  List<Task> tasks = [];
  List<Note> notes = [];
  // Ayarlardan seçilen müzik uygulaması. 'phone' = telefonda adı "Müzik" olan uygulama; aksi halde paket adı.
  String musicApp = 'phone';
  String musicAppLabel = 'Müzik (telefonun kendi uygulaması)';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    tasks = (jsonDecode(p.getString('tasks') ?? '[]') as List).map((e) => Task.fromJson(e)).toList();
    notes = (jsonDecode(p.getString('notes') ?? '[]') as List).map((e) => Note.fromJson(e)).toList();
    final m = p.getString('musicapp2');
    if (m != null) {
      musicApp = m;
      musicAppLabel = p.getString('musicapplabel') ?? musicAppLabel;
    }
    notifyListeners();
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('tasks', jsonEncode(tasks.map((e) => e.toJson()).toList()));
    await p.setString('notes', jsonEncode(notes.map((e) => e.toJson()).toList()));
    await p.setString('musicapp2', musicApp);
    await p.setString('musicapplabel', musicAppLabel);
    notifyListeners();
  }
}

String two(int n) => n.toString().padLeft(2, '0');
String fmt(DateTime d) => '${two(d.day)}.${two(d.month)}.${d.year}  ${two(d.hour)}:${two(d.minute)}';
const _months = ['Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', 'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık'];
const _days = ['Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi', 'Pazar'];
String longDate(DateTime d) => '${d.day} ${_months[d.month - 1]}, ${_days[d.weekday - 1]}';

// ---------- Yerel komut çözücü (internet ve API anahtarı gerekmez) ----------
// Söylenen ya da yazılan Türkçe cümledeki kalıpları tanır ve eyleme çevirir.
// Dönen değer: {'say': 'kullanıcıya söylenecek cevap', 'actions': [...]}

String trLower(String s) => s.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

String trCap(String s) {
  if (s.isEmpty) return s;
  final f = s[0] == 'i' ? 'İ' : s[0] == 'ı' ? 'I' : s[0].toUpperCase();
  return f + s.substring(1);
}

const _onesW = {
  'sıfır': 0, 'bir': 1, 'iki': 2, 'üç': 3, 'dört': 4, 'dörd': 4,
  'beş': 5, 'altı': 6, 'yedi': 7, 'sekiz': 8, 'dokuz': 9,
};
const _tensW = {'on': 10, 'yirmi': 20, 'otuz': 30, 'kırk': 40, 'elli': 50};
const _numSuffixes = ['', 'e', 'a', 'ye', 'ya', 'de', 'da', 'te', 'ta', 'i', 'ı', 'u', 'ü', 'yi', 'yı', 'yu', 'yü'];

(int, String)? _numWord(String tok, Map<String, int> table) {
  for (final e in table.entries) {
    if (tok.startsWith(e.key) && _numSuffixes.contains(tok.substring(e.key.length))) {
      return (e.value, tok.substring(e.key.length));
    }
  }
  return null;
}

/// Cümleyi küçük harfli kelimelere ayırır, yazıyla söylenen sayıları rakama çevirir
/// ("yedi buçuk" -> "7 buçuk", "on beşte" -> "15te").
List<String> _tokens(String text) {
  var t = trLower(text).replaceAll(RegExp("['’`´]"), '');
  t = t.replaceAll(RegExp(r'[,!?;:"()]'), ' ').replaceAll(RegExp(r'(?<!\d)\.|\.(?!\d)'), ' ');
  final raw = t.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final out = <String>[];
  for (var i = 0; i < raw.length; i++) {
    final w = raw[i];
    final ten = _numWord(w, _tensW);
    if (ten != null) {
      if (ten.$2.isEmpty && i + 1 < raw.length) {
        final one = _numWord(raw[i + 1], _onesW);
        if (one != null && one.$1 > 0) {
          out.add('${ten.$1 + one.$1}${one.$2}');
          i++;
          continue;
        }
      }
      out.add('${ten.$1}${ten.$2}');
      continue;
    }
    final one = _numWord(w, _onesW);
    out.add(one != null ? '${one.$1}${one.$2}' : w);
  }
  return out;
}

int? _lead(String tok) {
  final m = RegExp(r'^(\d+)').firstMatch(tok);
  return m == null ? null : int.parse(m.group(1)!);
}

bool _has(List<String> tk, List<String> prefixes) => tk.any((w) => prefixes.any(w.startsWith));

const _notClockUnits = ['dakika', 'dk', 'saniye', 'sn', 'saat', 'gün', 'hafta', 'ay', 'yıl', 'kilo', 'kg', 'tane', 'adet', 'litre', 'lira', 'tl', 'kişi', 'sayfa'];

/// Saat bilgisini bulur: "7 buçuk", "saat 18.30", "akşam 6", "7ye çeyrek kala", "öğlen".
/// strict=true iken sadece saat olduğu belli olan sayıları kabul eder (görevlerde "3 kitap" saat sanılmasın diye).
(int, int)? _parseTime(List<String> tk, {bool strict = false}) {
  final j = tk.join(' ');
  final ctx = RegExp(r'saat|sabah|akşam|öğle|gece|buçu|çeyrek|geçe|kala').hasMatch(j);
  int? h, m;
  final hm = RegExp(r'(?:^|\s)(\d{1,2})[:.](\d{2})').firstMatch(j);
  if (hm != null) {
    h = int.parse(hm.group(1)!);
    m = int.parse(hm.group(2)!);
  } else {
    for (var i = 0; i < tk.length; i++) {
      final n = _lead(tk[i]);
      if (n == null) continue;
      final next = i + 1 < tk.length ? tk[i + 1] : '';
      if (_notClockUnits.any(next.startsWith)) continue;
      if (next.startsWith('geçe') || next.startsWith('kala')) continue;
      final prevSaat = i > 0 && tk[i - 1].startsWith('saat');
      if (strict && !ctx && !prevSaat && !RegExp(r'^\d+(de|da|te|ta|e|a|ye|ya)$').hasMatch(tk[i])) continue;
      h = n;
      final nn = _lead(next);
      final after = i + 2 < tk.length ? tk[i + 2] : '';
      if (nn != null && nn < 60 && !_notClockUnits.any(after.startsWith)) {
        if (after.startsWith('kala')) {
          h = n - 1;
          m = 60 - nn;
        } else {
          m = nn;
        }
      }
      break;
    }
  }
  if (h == null) {
    if (j.contains('öğle')) {
      h = 12;
      m = 0;
    } else {
      return null;
    }
  }
  m ??= 0;
  if (j.contains('buçu')) m = 30;
  if (j.contains('çeyrek')) {
    if (j.contains('kala')) {
      h = h - 1;
      m = 45;
    } else {
      m = 15;
    }
  }
  if (h < 12 && (j.contains('akşam') || j.contains('öğleden sonra') || (j.contains('gece') && h >= 7))) h += 12;
  if (h < 0) h += 24;
  if (h > 23 || m > 59) return null;
  return (h, m);
}

/// Süre bulur: "10 dakika", "1 buçuk saat", "yarım saat", "2 saat 15 dakika" -> saniye.
int? _parseDuration(List<String> tk) {
  var j = tk.join(' ');
  var sec = 0;
  int unit(String u) => u.startsWith('saat') ? 3600 : (u.startsWith('dakika') || u == 'dk') ? 60 : 1;
  j = j.replaceAllMapped(RegExp(r'(\d+)\s*buçuk\s*(saat|dakika)'), (x) {
    final u = unit(x.group(2)!);
    sec += int.parse(x.group(1)!) * u + u ~/ 2;
    return ' ';
  });
  j = j.replaceAllMapped(RegExp(r'yarım\s*(saat|dakika)'), (x) {
    sec += unit(x.group(1)!) ~/ 2;
    return ' ';
  });
  for (final x in RegExp(r'(\d+)\s*(saat|dakika|dk|saniye|sn)').allMatches(j)) {
    sec += int.parse(x.group(1)!) * unit(x.group(2)!);
  }
  return sec > 0 ? sec : null;
}

String _fmtDur(int sec) {
  final h = sec ~/ 3600, m = (sec % 3600) ~/ 60, s = sec % 60;
  return [if (h > 0) '$h saat', if (m > 0) '$m dakika', if (s > 0) '$s saniye'].join(' ');
}

const _dayNames = ['pazartesi', 'salı', 'çarşamba', 'perşembe', 'cumartesi', 'cuma', 'pazar'];
const _dayIdx = [1, 2, 3, 4, 6, 5, 7];

DateTime? _parseDay(List<String> tk, DateTime now) {
  final j = tk.join(' ');
  final today = DateTime(now.year, now.month, now.day);
  if (j.contains('yarından sonra') || j.contains('öbür gün')) return today.add(const Duration(days: 2));
  if (j.contains('yarın')) return today.add(const Duration(days: 1));
  if (j.contains('bugün') || j.contains('bu akşam') || j.contains('bu sabah')) return today;
  for (var k = 0; k < _dayNames.length; k++) {
    if (tk.any((w) => w.startsWith(_dayNames[k]))) {
      var d = (_dayIdx[k] - now.weekday + 7) % 7;
      if (d == 0) d = 7;
      return today.add(Duration(days: d));
    }
  }
  return null;
}

DateTime? _parseDue(List<String> tk, DateTime now) {
  final day = _parseDay(tk, now);
  final t = _parseTime(tk, strict: true);
  if (day == null && t == null) return null;
  final d = day ?? DateTime(now.year, now.month, now.day);
  final (h, m) = t ?? (9, 0);
  var due = DateTime(d.year, d.month, d.day, h, m);
  if (day == null && due.isBefore(now)) due = due.add(const Duration(days: 1));
  return due;
}

/// Telefon numarası: art arda gelen rakam gruplarını birleştirir ("0532 123 45 67").
String? _phone(List<String> tk) {
  var best = '', cur = '';
  for (final w in tk) {
    final d = w.replaceAll(RegExp(r'[^0-9+]'), '');
    if (d.isNotEmpty && RegExp(r'^\+?\d+$').hasMatch(d) && d.length == w.replaceAll(RegExp(r'[-]'), '').length) {
      cur += d;
    } else {
      if (cur.length > best.length) best = cur;
      cur = '';
    }
  }
  if (cur.length > best.length) best = cur;
  return best.replaceAll('+', '').length >= 7 ? best : null;
}

String _rest(List<String> tk, Set<String> stop, {bool dropNumbers = false}) => tk
    .where((w) => !stop.contains(w))
    .where((w) => !(dropNumbers && RegExp(r'^\d').hasMatch(w)))
    .join(' ')
    .trim();

const _appWords = {
  'whatsapp': 'whatsapp', 'vatsap': 'whatsapp', 'watsap': 'whatsapp', 'wats': 'whatsapp',
  'youtube': 'youtube', 'yutup': 'youtube', 'yutub': 'youtube',
  'spotify': 'spotify', 'spotifay': 'spotify',
  'instagram': 'instagram', 'insta': 'instagram',
  'chrome': 'chrome', 'krom': 'chrome', 'tarayıcı': 'chrome',
  'gmail': 'gmail', 'mail': 'gmail', 'eposta': 'gmail', 'e-posta': 'gmail',
  'kamera': 'camera', 'ayarlar': 'settings',
};

const _appNames = {
  'whatsapp': 'WhatsApp', 'youtube': 'YouTube', 'spotify': 'Spotify', 'instagram': 'Instagram',
  'chrome': 'Chrome', 'gmail': 'Gmail', 'camera': 'Kamera', 'settings': 'Ayarlar', 'maps': 'Haritalar',
};

const _fillers = {'lütfen', 'bana', 'hadi', 'bir', '1', 'şunu', 'şu', 'bi', 'acaba', 'misin', 'mısın', 'musun', 'müsün', 'ister', 'mi', 'mı'};

const _helpText = 'Şunları yapabilirim: alarm kurmak ("yarın 7 buçuğa alarm kur"), zamanlayıcı ("10 dakika zamanlayıcı"), '
    'görev eklemek ("akşam 6 için market görevi ekle"), not almak ("not al ekmek alınacak"), '
    'müzik uygulamasında çalmak ("Şah Şehin çalma listesini çal", "Tarkan çal"), YouTube ("YouTube\'da lofi müzik aç"), '
    'harita ("en yakın eczaneyi haritada göster"), uygulama açmak ("WhatsApp\'ı aç"), '
    'internette aramak ("Google\'da hava durumu ara"), rehberden aramak ("annemi ara"), WhatsApp\'tan aramak ("WhatsApp\'tan annemi ara", "WhatsApp\'tan annemi görüntülü ara"), '
    'istediğin uygulamadan mesaj yazmak ("WhatsApp\'tan anneme geliyorum diye yaz", "Telegram\'dan Ahmet\'e selam yaz", "anneme mesaj at geliyorum"), '
    'telefondaki her uygulamayı açmak ("Instagram\'ı aç", "TikTok aç", "hesap makinesini aç"), '
    'feneri açıp kapatmak, sesi açıp kısmak ("sesi aç", "sessize al"), şarjı söylemek ("şarj kaç"), '
    'Wi-Fi / Bluetooth ayarını açmak, video çekmek, saati ve görevlerini söylemek. '
    'Birden çok şeyi "ve" ile birlikte söyleyebilirsin: "feneri aç ve Şah Şehin çalma listesini çal".';

// ---------- Birden çok komut ----------
// "feneri aç ve müzik çal" gibi cümleleri parçalara ayırır. Her parçada bir komut fiili yoksa bölmez
// (böylece "ekmek ve süt al diye yaz" gibi mesajlar bölünmez).
const _cmdVerbs = {
  'ara', 'arar', 'arasana', 'aç', 'açar', 'açsana', 'çal', 'çalar', 'çalsana', 'kapat', 'kapatır', 'kapatsana', 'kur',
  'kurar', 'ekle', 'ekler', 'yaz', 'yazar', 'yazsana', 'gönder', 'at', 'atar', 'yolla', 'oynat', 'göster', 'hatırlat',
  'başlat', 'kıs', 'arttır', 'artır', 'azalt', 'söyle', 'dinle', 'gir', 'al', 'kaç', 'çek', 'söndür', 'yükselt',
};

// Yarım kalan mesaj: Dijisa "Ne yazayım?" ya da "Kime yazayım?" diye sorduysa bir sonraki cümle cevaptır.
Map<String, dynamic>? _pendingMsg;

Map<String, dynamic> parseMulti(String cmd, Store s, DateTime now) {
  final pend = _pendingMsg;
  if (pend != null) {
    _pendingMsg = null;
    final t = cmd.trim();
    if ({'iptal', 'vazgeç', 'vazgeçtim', 'boşver', 'hayır', 'gerek yok'}.contains(trLower(t))) {
      return {'say': 'Tamam, iptal ettim.', 'actions': []};
    }
    final a = Map<String, dynamic>.from(pend);
    if (a['need'] == 'text') {
      a['text'] = trCap(t);
    } else {
      a['name'] = _tokens(t).join(' ');
    }
    a.remove('need');
    return {
      'say': 'Tamam.',
      'actions': [a]
    };
  }
  // Mesajın içinde "ve" geçebilir ("ekmek ve süt al diye yaz"): mesaj komutlarını bölme.
  final tk0 = _tokens(cmd);
  if (tk0.contains('diye') || tk0.any(_msgWords.contains)) return parseCommand(cmd, s, now);
  final parts = cmd
      .split(RegExp(r'\s+(?:ve sonra|sonra da|ardından|ve)\s+', caseSensitive: false))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  bool hasVerb(String p) => _tokens(p).any(_cmdVerbs.contains);
  if (parts.length < 2 || !parts.every(hasVerb)) return parseCommand(cmd, s, now);
  final says = <String>[];
  final actions = <Map<String, dynamic>>[];
  for (final p in parts) {
    final d = parseCommand(p, s, now);
    says.add(d['say'].toString());
    actions.addAll((d['actions'] as List).map((a) => Map<String, dynamic>.from(a as Map)));
  }
  return {'say': says.join(' '), 'actions': actions};
}

// ---------- Telefon işlemleri (fener, ses, şarj, ayarlar) ----------
Map<String, dynamic>? _deviceCommand(List<String> tk, String j) {
  Map<String, dynamic> r(String say, Map<String, dynamic> a) => {
        'say': say,
        'actions': [a]
      };
  final off = _has(tk, ['kapat', 'söndür']);
  final open = _has(tk, ['aç']);
  if (tk.any({'fener', 'feneri', 'fenerini', 'feneriyi', 'flaş', 'flaşı', 'flaşını', 'flash', 'flashı'}.contains)) {
    return r(off ? 'Feneri kapatıyorum.' : 'Feneri açıyorum.', {'type': 'torch', 'on': !off});
  }
  if (tk.any({'ses', 'sesi', 'sesini', 'sesleri', 'sessize', 'sessiz'}.contains)) {
    if (tk.contains('sessize') || tk.contains('sessiz') || off) return r('Sesi kapatıyorum.', {'type': 'volume', 'dir': 'mute'});
    if (_has(tk, ['kıs', 'azalt', 'düşür', 'alçalt'])) return r('Sesi kısıyorum.', {'type': 'volume', 'dir': 'down'});
    if (j.contains('en yüksek') || _has(tk, ['full', 'sonuna', 'fulle'])) {
      return r('Sesi sonuna kadar açıyorum.', {'type': 'volume', 'dir': 'max'});
    }
    if (open || _has(tk, ['arttır', 'artır', 'yükselt'])) return r('Sesi açıyorum.', {'type': 'volume', 'dir': 'up'});
  }
  if (_has(tk, ['şarj', 'batarya']) || (tk.any({'pil', 'pilim', 'pili'}.contains))) {
    if (!_has(tk, ['ara', 'aleti', 'cihazı'])) return r('Şarja bakıyorum.', {'type': 'battery'});
  }
  if (_has(tk, ['wifi', 'wi-fi', 'vayfay', 'kablosuz'])) {
    return r('Wi-Fi ayarını açıyorum.', {'type': 'settings', 'page': 'wifi'});
  }
  if (_has(tk, ['bluetooth', 'blutut', 'bluetut', 'blutuz'])) {
    return r('Bluetooth ayarını açıyorum.', {'type': 'settings', 'page': 'bluetooth'});
  }
  if (j.contains('mobil veri')) return r('Mobil veri ayarını açıyorum.', {'type': 'settings', 'page': 'internet'});
  if (j.contains('uçak mod')) return r('Uçak modu ayarını açıyorum.', {'type': 'settings', 'page': 'airplane'});
  if (_has(tk, ['parlaklı'])) return r('Ekran ayarını açıyorum.', {'type': 'settings', 'page': 'display'});
  if (_has(tk, ['konum', 'gps']) && (open || off)) {
    return r('Konum ayarını açıyorum.', {'type': 'settings', 'page': 'location'});
  }
  if (j.contains('video çek') || j.contains('video kayd')) return r('Video kamerasını açıyorum.', {'type': 'open_app', 'app': 'video'});
  return null;
}

// ---------- Mesaj (SMS, WhatsApp, Telegram, Instagram...) ----------
const _msgApps = <String, (String, String)>{
  'whatsapp': ('whatsapp', 'WhatsApp'), 'vatsap': ('whatsapp', 'WhatsApp'), 'watsap': ('whatsapp', 'WhatsApp'),
  'wats': ('whatsapp', 'WhatsApp'), 'wp': ('whatsapp', 'WhatsApp'),
  'telegram': ('telegram', 'Telegram'), 'telgram': ('telegram', 'Telegram'),
  'instagram': ('instagram', 'Instagram'), 'insta': ('instagram', 'Instagram'),
  'messenger': ('messenger', 'Messenger'), 'mesencır': ('messenger', 'Messenger'), 'facebook': ('messenger', 'Messenger'),
  'signal': ('signal', 'Signal'), 'discord': ('discord', 'Discord'), 'snapchat': ('snapchat', 'Snapchat'),
  'snap': ('snapchat', 'Snapchat'), 'sms': ('sms', 'SMS'),
  'gmail': ('email', 'E-posta'), 'mail': ('email', 'E-posta'), 'eposta': ('email', 'E-posta'), 'e-posta': ('email', 'E-posta'),
};
const _sharePkgs = {
  'telegram': 'org.telegram.messenger', 'instagram': 'com.instagram.android', 'messenger': 'com.facebook.orca',
  'signal': 'org.thoughtcrime.securesms', 'discord': 'com.discord', 'snapchat': 'com.snapchat.android',
};
const _msgVerbs = {
  'yaz', 'yazar', 'yazsana', 'yazın', 'gönder', 'gönderir', 'göndersene', 'yolla', 'yollar', 'yollasana', 'at', 'atar',
  'atsana', 'ilet', 'söyle', 'söylesene',
};
const _msgWords = {'mesaj', 'mesajı', 'mesajını', 'sms', 'smsi'};
const _msgEdge = {..._msgVerbs, ..._msgWords, 'bir', 'lütfen', 'hadi', 'şu', 'şunu', 'olarak', 'diye', 'de', 'ki', 'bana', 'şöyle'};

String _plainW(String w) => trLower(w).replaceAll(RegExp(r'[,!?;:.()"]'), '');
String _baseW(String w) => _plainW(w).split(RegExp("['’`´]")).first;
String _noAposW(String w) => _plainW(w).replaceAll(RegExp("['’`´]"), '');
bool _looksDative(String raw) {
  final p = _plainW(raw);
  if (RegExp("['’`´](y|n)?[ae]\$").hasMatch(p)) return true;
  final w = _noAposW(raw);
  return w.length >= 4 && (w.endsWith('me') || w.endsWith('ma') || w.endsWith('ye') || w.endsWith('ya') ||
      w.endsWith('e') || w.endsWith('a'));
}

Map<String, dynamic>? _messageCommand(String cmd, List<String> tk) {
  final hasMsgWord = tk.any(_msgWords.contains);
  final hasVerb = tk.any(_msgVerbs.contains);
  final hasDiye = tk.contains('diye');
  // Ses tanıma bazen eki ayırır: "Ahmet e", "Ali ye" -> "Ahmet'e", "Ali'ye"
  final words = <String>[];
  for (final w in cmd.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty)) {
    if (words.isNotEmpty && {'e', 'a', 'ye', 'ya', 'ne', 'na'}.contains(_noAposW(w))) {
      words[words.length - 1] = "${words.last}'$w";
    } else {
      words.add(w);
    }
  }
  final diye = words.indexWhere((w) => _noAposW(w) == 'diye');
  final removed = <int>{};

  // Uygulama ("WhatsApp'tan", "Telegram üzerinden"...)
  (String, String)? app;
  for (var i = 0; i < words.length; i++) {
    if (diye >= 0 && i > diye) break;
    final b = _baseW(words[i]);
    String? k;
    for (final key in _msgApps.keys) {
      if (b.startsWith(key)) {
        k = key;
        break;
      }
    }
    if (k == null) continue;
    app = _msgApps[k];
    removed.add(i);
    if (i + 1 < words.length &&
        {'üzerinden', 'ile', 'den', 'dan', 'tan', 'ten', 'uygulamasından'}.contains(_noAposW(words[i + 1]))) {
      removed.add(i + 1);
    }
    break;
  }
  if (!(hasMsgWord || (hasVerb && (hasDiye || app != null)))) return null;
  // Uygulama söylenmediyse WhatsApp kullan ("SMS" ya da "kısa mesaj" denirse SMS).
  app ??= tk.contains('kısa') ? ('sms', 'SMS') : ('whatsapp', 'WhatsApp');

  // Numara söylendiyse
  String? number;
  final numMatch = RegExp(r'\+?\d[\d ]{8,}\d').firstMatch(cmd);
  if (numMatch != null) {
    number = numMatch.group(0)!.replaceAll(' ', '');
    for (var i = 0; i < words.length; i++) {
      final w = _noAposW(words[i]);
      if (RegExp(r'^\+?\d+$').hasMatch(w) || {'numarasına', 'numaraya', 'numarası', 'numara'}.contains(w)) removed.add(i);
    }
  }

  // Alıcı: yönelme eki almış ilk sözcük ("anneme", "Ahmet'e", "Ali Yılmaz'a")
  var recStart = -1, recEnd = -1;
  if (number == null) {
    for (var i = 0; i < words.length; i++) {
      if (removed.contains(i)) continue;
      final w = _noAposW(words[i]);
      if (_msgEdge.contains(w) || _fillers.contains(w)) continue;
      if (_looksDative(words[i])) {
        recStart = recEnd = i;
        final prev = i - 1;
        if (prev >= 0 &&
            !removed.contains(prev) &&
            !_msgEdge.contains(_noAposW(words[prev])) &&
            words[prev].isNotEmpty &&
            words[prev][0] != words[prev][0].toLowerCase() &&
            RegExp("['’`´]").hasMatch(words[i])) {
          recStart = prev; // "Ali Yılmaz'a" gibi iki sözcüklü isim
        }
        break;
      }
    }
  }
  String? name;
  if (recStart >= 0) {
    name = [for (var i = recStart; i <= recEnd; i++) _noAposW(words[i])].join(' ');
    for (var i = recStart; i <= recEnd; i++) {
      removed.add(i);
    }
  }

  // Mesajın metni
  List<int> idx;
  if (diye >= 0) {
    final before = [for (var i = 0; i < diye; i++) if (!removed.contains(i)) i];
    idx = recStart >= 0 && recStart < diye ? before.where((i) => i > recEnd).toList() : before;
  } else {
    idx = [for (var i = (recEnd >= 0 ? recEnd + 1 : 0); i < words.length; i++) if (!removed.contains(i)) i];
    if (idx.every((i) => _msgEdge.contains(_noAposW(words[i]))) && recStart > 0) {
      idx = [for (var i = 0; i < recStart; i++) if (!removed.contains(i)) i];
    }
  }
  while (idx.isNotEmpty && _msgEdge.contains(_noAposW(words[idx.first]))) {
    idx.removeAt(0);
  }
  while (idx.isNotEmpty && _msgEdge.contains(_noAposW(words[idx.last]))) {
    idx.removeLast();
  }
  final text = trCap(idx.map((i) => words[i]).join(' ').replaceAll(RegExp(r'^[\s,:;\-]+|[\s,:;\-]+$'), ''));

  Map<String, dynamic> r(String say, [List<Map<String, dynamic>> a = const []]) => {'say': say, 'actions': a};
  final base = {'type': 'send_msg', 'app': app.$1, 'appName': app.$2, 'name': name, 'number': number, 'text': text};
  final needsRecipient = app.$1 == 'sms' || app.$1 == 'whatsapp';
  if (text.isEmpty) {
    _pendingMsg = {...base, 'need': 'text'};
    return r('${name == null ? '' : '${trCap(name)} için '}ne yazayım?');
  }
  if (needsRecipient && name == null && number == null) {
    _pendingMsg = {...base, 'need': 'name'};
    return r('Kime yazayım?');
  }
  final who = name ?? number ?? '';
  return r('${app.$2} ile ${who.isEmpty ? '' : '${trCap(who)} için '}mesaj hazırlıyorum: "$text"', [
    {'type': 'send_msg', 'app': app.$1, 'appName': app.$2, 'name': name, 'number': number, 'text': text}
  ]);
}

Map<String, dynamic> parseCommand(String cmd, Store s, DateTime now) {
  Map<String, dynamic> r(String say, [List<Map<String, dynamic>> actions = const []]) =>
      {'say': say, 'actions': actions};
  String enc(String q) => Uri.encodeComponent(q);

  final tk = _tokens(cmd);
  final j = tk.join(' ');
  if (tk.isEmpty) return r('Seni duyamadım, tekrar söyler misin?');

  // --- Bilgi soruları ---
  if (j.contains('saat kaç')) return r('Saat ${two(now.hour)}:${two(now.minute)}.');
  if (j.contains('ayın kaçı') || j.contains('günlerden ne') || j.contains('tarih ne') || j.contains('bugün ne günü')) {
    return r('Bugün ${longDate(now)} ${now.year}.');
  }
  if (j.contains('neler yapabilirsin') || j.contains('ne yapabilirsin') || tk.first == 'yardım') return r(_helpText);

  // --- Mesaj (istenen uygulamadan) ---
  final msg = _messageCommand(cmd, tk);
  if (msg != null) return msg;

  // --- Telefon işlemleri: fener, ses, şarj, Wi-Fi, Bluetooth, video ---
  final dev = _deviceCommand(tk, j);
  if (dev != null) return dev;

  final addWords = ['ekle', 'oluştur', 'kaydet', 'yaz', 'koy', 'gir'];
  final isTaskWord = _has(tk, ['görev', 'yapılacak']);
  if (isTaskWord && !_has(tk, addWords) && !j.contains('hatırlat')) {
    final open = s.tasks.where((t) => !t.done).toList();
    if (open.isEmpty) return r('Açık görevin yok.');
    final list = open.take(5).map((t) => t.title + (t.due == null ? '' : ' (${fmt(t.due!)})')).join(', ');
    return r('${open.length} açık görevin var: $list${open.length > 5 ? ' ve diğerleri' : ''}.');
  }
  if (_has(tk, ['notlarım', 'notlarımı', 'notları']) && !_has(tk, addWords)) {
    if (s.notes.isEmpty) return r('Hiç notun yok.');
    return r('Son notların: ${s.notes.take(3).map((n) => n.text).join(' | ')}');
  }

  // --- Zamanlayıcı ---
  if (_has(tk, ['zamanlayıcı', 'sayaç', 'kronometre']) || j.contains('geri sayım')) {
    final sec = _parseDuration(tk);
    if (sec == null) return r('Kaç dakikalık zamanlayıcı kurayım?');
    return r('Zamanlayıcı başladı: ${_fmtDur(sec)}.', [
      {'type': 'timer', 'seconds': sec, 'label': 'Dijisa'}
    ]);
  }

  // --- Alarm ---
  if (_has(tk, ['alarm', 'uyandır'])) {
    final t = _parseTime(tk);
    if (t == null) return r('Alarmı saat kaça kurayım?');
    final (h, m) = t;
    return r('Alarm kuruldu: ${two(h)}:${two(m)}.', [
      {'type': 'alarm', 'hour': h, 'minute': m, 'label': 'Dijisa'}
    ]);
  }

  // --- Not ---
  const notePhrases = ['not olarak kaydet', 'nota ekle', 'not ekle', 'not al', 'not et', 'not yaz', 'not düş', 'notu', 'not'];
  if (_has(tk, ['not']) && !_has(tk, ['notlar'])) {
    var text = trLower(cmd);
    for (final p in notePhrases) {
      final i = text.indexOf(RegExp('(^|\\s)$p(\\s|\$)'));
      if (i >= 0) {
        text = text.replaceFirst(RegExp('(^|\\s)$p(\\s|\$)'), ' ');
        break;
      }
    }
    text = text
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty && !{'bunu', 'şunu', 'lütfen', 'bir', 'olarak', 'bana', 'şöyle'}.contains(w))
        .join(' ')
        .replaceAll(RegExp(r'^[\s,:;.\-]+|[\s,:;\-]+$'), '');
    if (text.isEmpty) return r('Ne not alayım? Örneğin "not al ekmek alınacak" diyebilirsin.');
    s.notes.insert(0, Note(trCap(text), now));
    s.save();
    return r('Not alındı: ${trCap(text)}');
  }

  // --- Görev ---
  if ((isTaskWord && _has(tk, addWords)) || j.contains('hatırlat')) {
    final due = _parseDue(tk, now);
    const stop = {
      'görev', 'görevi', 'görevini', 'görevlere', 'görevlerime', 'görevlerimi', 'yapılacaklar', 'yapılacaklara',
      'ekle', 'ekler', 'eklesene', 'oluştur', 'kaydet', 'yaz', 'koy', 'gir', 'yeni', 'hatırlat', 'hatırlatır',
      'hatırlatsana', 'hatırlatma', 'hatırlatıcı', 'için', 'saat', 'saatte', 'yarın', 'yarından', 'sonra', 'bugün',
      'öbür', 'gün', 'sabah', 'sabahı', 'akşam', 'akşamı', 'öğlen', 'öğle', 'öğleden', 'gece', 'buçuk', 'buçukta',
      'buçuğa', 'çeyrek', 'geçe', 'kala', 'olarak', 'bu', 'de', 'da', 'ki', 'diye',
    };
    final title = tk
        .where((w) => !stop.contains(w) && !_fillers.contains(w))
        .where((w) => !RegExp(r'^\d').hasMatch(w))
        .where((w) => !_dayNames.any(w.startsWith))
        .join(' ')
        .trim();
    if (title.isEmpty) return r('Görevin adı ne olsun?');
    final task = Task(trCap(title), due: due);
    s.tasks.insert(0, task);
    s.save();
    return r('Görev eklendi: ${task.title}${due == null ? '' : ' (${fmt(due)})'}.');
  }

  // --- Telefon araması ---
  const searchHints = ['google', 'internet', 'webde', 'araştır', 'nedir', 'kimdir', 'nasıl', 'fiyat', 'hava'];
  final callWord = tk.any((w) => {'ara', 'arar', 'arasana', 'arayın', 'arayalım'}.contains(w)) || j.contains('telefon et');
  if (callWord && !_has(tk, searchHints) && !_has(tk, ['youtube', 'harita'])) {
    const waWords = ['whatsapp', 'vatsap', 'watsap', 'wats', 'wp'];
    final wa = _has(tk, waWords);
    final video = _has(tk, ['görüntülü', 'video']);
    final n = _phone(tk);
    if (n == null) {
      const stop = {
        'ara', 'arar', 'arasana', 'arayın', 'arayalım', 'telefon', 'et', 'eder', 'numarasını', 'numarayı', 'hemen',
        'şimdi', 'görüntülü', 'sesli', 'video', 'üzerinden', 'ile', 'den', 'dan', 'tan', 'ten',
      };
      final name = tk
          .where((w) => !stop.contains(w) && !_fillers.contains(w) && !waWords.any(w.startsWith))
          .join(' ')
          .trim();
      if (name.isEmpty) return r('Kimi arayayım?');
      return r(wa ? 'WhatsApp için rehberde arıyorum: $name' : 'Rehberde arıyorum: $name', [
        {'type': 'call_contact', 'name': name, 'whatsapp': wa, 'video': video}
      ]);
    }
    return r(wa ? 'WhatsApp\'tan arıyorum: $n' : 'Arıyorum: $n', [
      {'type': 'call', 'number': n, 'whatsapp': wa, 'video': video}
    ]);
  }

  // --- Müzik ---
  if (tk.any((w) => {'çal', 'çalsana', 'çalar', 'dinle', 'dinlet', 'oynat'}.contains(w)) ||
      _has(tk, ['müzik', 'şarkı', 'playlist']) ||
      j.contains('çalma liste')) {
    // Ses tanıma "çalma listesi"ni bazen "alma sistemi" / "alma listesi" diye duyuyor.
    final playlist = j.contains('çalma liste') ||
        j.contains('alma sistem') ||
        j.contains('alma liste') ||
        j.contains('çalma sistem') ||
        _has(tk, ['playlist', 'listesini', 'listemi', 'listeyi']);
    final youtube = _has(tk, ['youtube']);
    const stop = {
      'çal', 'çalsana', 'çalar', 'dinle', 'dinlet', 'oynat', 'başlat', 'aç', 'açar', 'açsana', 'youtube', 'youtubeda',
      'youtubedan', 'biraz', 'bize', 'çalma', 'listesi', 'listesini', 'listemi', 'listeyi', 'liste', 'listem',
      'playlist', 'playlisti', 'müzik', 'müzikte', 'müzikten', 'müziği', 'müzikler', 'uygulaması', 'uygulamasında',
      'uygulamasından', 'uygulamasını', 'uygulamada', 'uygulamadan', 'adlı', 'isimli', 'benim', 'çalmaya', 'başla',
      'spotify', 'spotifyda', 'spotifydan', 'uygulamam', 'uygulamamda', 'uygulamamdan', 'uygulamamı',
      'müziğimden', 'müziğim', 'müzikçalar', 'alma', 'sistemi', 'sistem', 'listesinden', 'listemden', 'şarkı',
      'şarkısı', 'şarkısını', 'şarkıları', 'şarkılarını',
    };
    final q = _rest(tk, {...stop, ..._fillers}).split(' ').map(trCap).join(' ');
    if (q.isEmpty) return r('Ne çalayım?');
    if (youtube) {
      return r('YouTube\'da açıyorum: $q', [
        {'type': 'open_url', 'url': 'https://www.youtube.com/results?search_query=${enc(q)}'}
      ]);
    }
    return r(playlist ? 'Müzik uygulamasında "$q" çalma listesini çalıyorum.' : 'Müzik uygulamasında çalıyorum: $q', [
      {'type': 'play_music', 'query': q, 'playlist': playlist}
    ]);
  }

  // --- Harita ---
  if (_has(tk, ['harita']) || j.contains('yol tarifi') || j.contains('en yakın') || tk.contains('nerede')) {
    const stop = {
      'harita', 'haritada', 'haritadan', 'haritayı', 'haritalar', 'haritaları', 'göster', 'gösterir', 'göstersene',
      'bul', 'bulur', 'aç', 'açar', 'yol', 'tarifi', 'ver', 'verir', 'nerede', 'konum', 'konumu',
    };
    final q = _rest(tk, {...stop, ..._fillers});
    if (q.isEmpty) {
      return r('Haritaları açıyorum.', [
        {'type': 'open_app', 'app': 'maps'}
      ]);
    }
    final url = j.contains('yol tarifi')
        ? 'https://www.google.com/maps/dir/?api=1&destination=${enc(q)}'
        : 'https://www.google.com/maps/search/?api=1&query=${enc(q)}';
    return r('Haritada gösteriyorum: $q', [
      {'type': 'open_url', 'url': url}
    ]);
  }

  // --- Uygulama açma ---
  String? app;
  String? appTok;
  for (final w in tk) {
    for (final e in _appWords.entries) {
      if (w.startsWith(e.key)) {
        app = e.value;
        appTok = w;
        break;
      }
    }
    if (app != null) break;
  }
  if (app != null) {
    if (app == 'youtube') {
      const stop = {'aç', 'açar', 'açsana', 'başlat', 'gir', 'ara', 'araştır', 'bul', 'de', 'da', 'video', 'videosu'};
      final q = tk.where((w) => w != appTok && !stop.contains(w) && !_fillers.contains(w)).join(' ').trim();
      if (q.isNotEmpty) {
        return r('YouTube\'da arıyorum: $q', [
          {'type': 'open_url', 'url': 'https://www.youtube.com/results?search_query=${enc(q)}'}
        ]);
      }
    }
    return r('${_appNames[app]} açılıyor.', [
      {'type': 'open_app', 'app': app}
    ]);
  }

  // --- Telefondaki herhangi bir uygulamayı adıyla açma ("TikTok aç", "hesap makinesini aç") ---
  const openVerbs = {'aç', 'açar', 'açsana', 'açın', 'başlat', 'başlatır', 'gir', 'çalıştır'};
  if (tk.any(openVerbs.contains)) {
    const stop = {
      'aç', 'açar', 'açsana', 'açın', 'başlat', 'başlatır', 'gir', 'çalıştır', 'uygulaması', 'uygulamasını', 'uygulamayı',
      'uygulama', 'programı', 'programını', 'oyunu', 'oyununu', 'benim', 'için',
    };
    final name = tk.where((w) => !stop.contains(w) && !_fillers.contains(w)).join(' ').trim();
    if (name.isNotEmpty) {
      return r('${trCap(name)} açılıyor.', [
        {'type': 'open_any', 'name': name}
      ]);
    }
  }

  // --- Sohbet kalıpları ---
  if (_has(tk, ['teşekkür', 'sağol', 'eyvallah']) || j.contains('sağ ol')) return r('Rica ederim!');
  if (j.contains('nasılsın')) return r('İyiyim, teşekkürler! Sana nasıl yardım edebilirim?');
  if (_has(tk, ['merhaba', 'selam', 'günaydın']) || tk.first == 'hey' || j.contains('iyi akşamlar')) {
    final greet = now.hour < 12 ? 'Günaydın' : now.hour < 18 ? 'İyi günler' : 'İyi akşamlar';
    return r('$greet! Ne yapmamı istersin?');
  }

  // --- İnternette arama ---
  if (callWord || _has(tk, searchHints)) {
    const stop = {
      'ara', 'arar', 'arasana', 'araştır', 'google', 'googleda', 'googledan', 'internette', 'internetten', 'webde',
      'bak', 'bakar', 'bul', 'aç',
    };
    final q = _rest(tk, {...stop, ..._fillers});
    if (q.isEmpty) return r('Ne arayayım?');
    return r('Google\'da arıyorum: $q', [
      {'type': 'open_url', 'url': 'https://www.google.com/search?q=${enc(q)}'}
    ]);
  }

  return r('Bunu anlayamadım. Örneğin "yarın 7 buçuğa alarm kur", "not al ekmek alınacak" ya da "neler yapabilirsin" diyebilirsin.');
}

// Telefon üreticilerinin "Müzik" uygulamaları. Biri yüklüyse her zaman o kullanılır.
// (build.yml'deki <queries> listesinde de bulunmaları gerekir, yoksa Android 11+ onları göstermez.)
const _oemMusicPkgs = [
  'com.miui.player', // Xiaomi / Redmi / POCO Müzik
  'com.sec.android.app.music', // Samsung Music
  'com.huawei.music', 'com.android.mediacenter', // Huawei Müzik
  'com.heytap.music', 'com.oppo.music', 'com.coloros.music', // OPPO / realme Müzik
  'com.oneplus.music', 'com.android.bbkmusic', // OnePlus / vivo Müzik
  'com.android.music', // Standart Android müzik
];
// Telefonun kendi müzik uygulaması yoksa denenecekler.
const _otherMusicPkgs = ['com.google.android.apps.youtube.music', 'com.spotify.music'];

// Ayarlardan seçilebilen müzik uygulamaları: (kimlik, ekranda görünen ad).
// 'phone' = telefonda adı "Müzik" olan uygulama (paket adı ne olursa olsun, adından bulunur).
const musicAppOptions = [
  ('phone', 'Müzik (telefonun kendi uygulaması)'),
  ('com.google.android.apps.youtube.music', 'YouTube Music'),
  ('com.spotify.music', 'Spotify'),
];
const _phoneMusicLabels = ['müzik', 'music', 'mi müzik', 'mi music', 'müzik çalar'];

/// Telefonda adı "Müzik" olan uygulamanın paket adı (MainActivity.kt bulur).
Future<String?> _findPhoneMusic() async {
  if (!Platform.isAndroid) return null;
  try {
    return await _waChannel.invokeMethod<String>('findByLabel', {'labels': _phoneMusicLabels});
  } catch (_) {
    return null;
  }
}

/// Telefondaki bütün uygulamalar: (paket adı, ad).
Future<List<(String, String)>> _installedApps() async {
  if (!Platform.isAndroid) return [];
  try {
    final l = await _waChannel.invokeMethod<List>('apps') ?? [];
    return [for (final m in l) ((m as Map)['pkg'].toString(), m['label'].toString())];
  } catch (_) {
    return [];
  }
}

Future<bool> _isInstalled(String pkg) async {
  if (!Platform.isAndroid) return false;
  if (pkg == 'phone') return await _findPhoneMusic() != null;
  final i = AndroidIntent(action: 'android.intent.action.MAIN', category: 'android.intent.category.LAUNCHER', package: pkg);
  return await i.canResolveActivity() == true;
}

/// Müzik uygulamasına "bunu ara ve çal" komutu gönderir (Android MEDIA_PLAY_FROM_SEARCH).
/// Ayarlardan seçilen uygulama kullanılır; o uygulama yoksa başka uygulamaya GEÇMEZ.
Future<String?> _playMusic(String q, bool playlist, Store s) async {
  final pref = s.musicApp;
  final args = <String, dynamic>{
    'query': q,
    'android.intent.extra.focus': playlist ? 'vnd.android.cursor.item/playlist' : 'vnd.android.cursor.item/*',
    if (playlist) 'android.intent.extra.playlist': q,
  };
  AndroidIntent intent([String? pkg]) => AndroidIntent(
        action: 'android.media.action.MEDIA_PLAY_FROM_SEARCH',
        package: pkg,
        arguments: args,
        flags: const [0x10000000],
      );
  Future<void> openYouTube() => launchUrl(
      Uri.parse('https://www.youtube.com/results?search_query=${Uri.encodeComponent(q)}'),
      mode: LaunchMode.externalApplication);

  // Uygulama "bul ve çal" komutunu destekliyorsa onunla çalar, desteklemiyorsa sadece açar.
  // Dönen değer: (uygulama bulundu mu, kullanıcıya söylenecek mesaj).
  Future<(bool, String?)> tryPkg(String pkg, String name) async {
    final i = intent(pkg);
    if (await i.canResolveActivity() == true) {
      await i.launch();
      return (true, null);
    }
    final open = AndroidIntent(
      action: 'android.intent.action.MAIN',
      category: 'android.intent.category.LAUNCHER',
      package: pkg,
      flags: const [0x10000000],
    );
    if (await open.canResolveActivity() == true) {
      await open.launch();
      return (
        true,
        playlist
            ? '$name açıldı. Bu uygulama listeyi kendiliğinden çalmayı desteklemiyor, "$q" listesine dokunman yeterli.'
            : '$name açıldı. Bu uygulama aramayı kendiliğinden yapamıyor, "$q" için arama yapman gerekiyor.'
      );
    }
    return (false, null);
  }

  // Ayarlardan belirli bir uygulama seçildiyse sadece onu kullan.
  if (pref == 'youtube') {
    await openYouTube();
    return null;
  }
  if (pref != 'auto') {
    final pkg = pref == 'phone' ? await _findPhoneMusic() : pref;
    final name = pref == 'phone' ? 'Müzik' : s.musicAppLabel;
    if (pkg == null) {
      return 'Telefonunda adı "Müzik" olan uygulamayı bulamadım. ⚙️ Ayarlar > "Telefondaki uygulamalardan seç" '
          'ile kendi müzik uygulamanı seçebilirsin.';
    }
    var played = false;
    try {
      played = await _waChannel.invokeMethod<bool>('playSearch', {'pkg': pkg, 'query': q, 'playlist': playlist}) == true;
    } catch (_) {}
    if (played) return null;
    var opened = false;
    try {
      opened = await _waChannel.invokeMethod<bool>('launch', {'pkg': pkg}) == true;
    } catch (_) {}
    if (opened) {
      return playlist
          ? '$name açıldı. Bu uygulama listeyi kendiliğinden çalmayı desteklemiyor, "$q" listesine dokunman yeterli.'
          : '$name açıldı. Bu uygulama aramayı kendiliğinden yapamıyor, "$q" için arama yapman gerekiyor.';
    }
    return '$name açılamadı. ⚙️ Ayarlardan başka bir müzik uygulaması seçebilirsin.';
  }

  // Otomatik: önce telefonun kendi müzik uygulaması, sonra YouTube Music / Spotify.
  for (final pkg in _oemMusicPkgs) {
    final (ok, msg) = await tryPkg(pkg, 'Müzik uygulaması');
    if (ok) return msg;
  }
  for (final pkg in _otherMusicPkgs) {
    final i = intent(pkg);
    if (await i.canResolveActivity() == true) {
      await i.launch();
      return null;
    }
  }
  final any = intent();
  if (await any.canResolveActivity() == true) {
    await any.launch();
    return null;
  }
  await openYouTube();
  return 'Müzik uygulaması bulamadım, YouTube\'da açıyorum.';
}

/// Telefondaki uygulamalar arasından birini seçtirir (aranabilir liste).
Future<(String, String)?> _pickApp(BuildContext context) async {
  final apps = await _installedApps();
  if (!context.mounted) return null;
  var filter = '';
  return showDialog<(String, String)>(
    context: context,
    builder: (_) => StatefulBuilder(builder: (ctx, setS) {
      final f = trLower(filter);
      final shown = apps.where((a) => trLower(a.$2).contains(f)).toList();
      return AlertDialog(
        title: const Text('Uygulama seç'),
        content: SizedBox(
          width: double.maxFinite,
          height: 420,
          child: Column(children: [
            TextField(
              autofocus: false,
              decoration: const InputDecoration(hintText: 'Ara (ör. Müzik)', prefixIcon: Icon(Icons.search)),
              onChanged: (v) => setS(() => filter = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: apps.isEmpty
                  ? const Center(child: Text('Uygulama listesi alınamadı.'))
                  : ListView(children: [
                      for (final a in shown)
                        ListTile(dense: true, title: Text(a.$2), subtitle: Text(a.$1), onTap: () => Navigator.pop(ctx, a)),
                    ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç'))],
      );
    }),
  );
}

/// Ayarlar: müzik uygulaması seçimi.
Future<void> showSettings(BuildContext context, Store store) {
  return showDialog(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Ayarlar'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Müzik uygulaması', style: Theme.of(ctx).textTheme.titleMedium),
            for (final o in [
              ...musicAppOptions,
              // Listeden seçilmiş başka bir uygulama varsa onu da göster.
              if (!musicAppOptions.any((o) => o.$1 == store.musicApp)) (store.musicApp, store.musicAppLabel),
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(store.musicApp == o.$1 ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: Theme.of(ctx).colorScheme.primary),
                title: Text(o.$2),
                subtitle: FutureBuilder<bool>(
                  future: _isInstalled(o.$1),
                  builder: (_, snap) => Text(
                    snap.data == null ? '...' : snap.data! ? 'Yüklü' : 'Bulunamadı',
                    style: TextStyle(color: snap.data == false ? Theme.of(ctx).colorScheme.error : null),
                  ),
                ),
                onTap: () {
                  setS(() {
                    store.musicApp = o.$1;
                    store.musicAppLabel = o.$2;
                  });
                  store.save();
                },
              ),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              icon: const Icon(Icons.apps),
              label: const Text('Telefondaki uygulamalardan seç'),
              onPressed: () async {
                final a = await _pickApp(ctx);
                if (a == null) return;
                setS(() {
                  store.musicApp = a.$1;
                  store.musicAppLabel = a.$2;
                });
                store.save();
              },
            ),
            const SizedBox(height: 8),
            Text(
              'Spotify ve YouTube Music çalma listesini kendiliğinden çalar (liste o uygulamada kayıtlı olmalı). '
              'Telefonun Müzik uygulaması sadece açılır, listeye senin dokunman gerekir.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const Divider(height: 28),
            Text("WhatsApp'ta otomatik gönder / ara", style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 4),
            FutureBuilder<bool>(
              future: _autoOn(),
              builder: (_, snap) {
                final on = snap.data == true;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(on ? Icons.check_circle : Icons.error_outline,
                      color: on ? Colors.green : Theme.of(ctx).colorScheme.error),
                  title: Text(snap.data == null ? '...' : on ? 'Açık' : 'Kapalı'),
                  subtitle: Text(on
                      ? 'Mesajları ve aramaları senin dokunmana gerek kalmadan yapar.'
                      : 'Açmak için dokun: Erişilebilirlik > Yüklü uygulamalar > "Dijisa otomatik gönder" > Aç. '
                          'Sonra buraya dönüp tekrar dokun.'),
                  onTap: () async {
                    if (!on) {
                      try {
                        await _waChannel.invokeMethod('openA11y');
                      } catch (_) {}
                    }
                    setS(() {});
                  },
                );
              },
            ),
            Text(
              'Bu izin sadece WhatsApp ekranını görür ve yalnızca sen bir komut verdiğinde Gönder / Ara düğmesine basar.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ]),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Tamam')),
        ],
      ),
    ),
  );
}

/// "ahmeti" -> ["ahmeti", "ahmet"], "ayşeyi" -> [..., "ayşe"] gibi ek almış isim biçimleri.
List<String> _nameVariants(String w) {
  final out = {w};
  // "-i" (annemi, ahmeti) ve "-e" (anneme, ahmete) ekleri.
  for (final suf in ['yı', 'yi', 'yu', 'yü', 'nı', 'ni', 'nu', 'nü', 'ya', 'ye', 'na', 'ne', 'ı', 'i', 'u', 'ü', 'a', 'e']) {
    if (w.length > suf.length + 2 && w.endsWith(suf)) out.add(w.substring(0, w.length - suf.length));
  }
  // "annem" -> "anne", "babam" -> "baba" (rehberde "Anne" diye kayıtlıysa)
  for (final v in out.toList()) {
    if (v.length > 4 && v.endsWith('m')) out.add(v.substring(0, v.length - 1));
  }
  return out.toList();
}

fc.Contact? _bestContact(List<fc.Contact> list, String query) {
  final variants = query.split(' ').where((w) => w.isNotEmpty).map(_nameVariants).toList();
  if (variants.isEmpty) return null;
  fc.Contact? best;
  var bestScore = 0;
  for (final c in list) {
    if (c.phones.isEmpty) continue;
    final dn = trLower(c.displayName ?? '').replaceAll(RegExp("['’]"), '').trim();
    if (dn.isEmpty) continue;
    final words = dn.split(RegExp(r'\s+'));
    var score = 0;
    for (final vs in variants) {
      var s = 0;
      for (final v in vs) {
        if (words.contains(v)) {
          if (s < 3) s = 3;
        } else if (words.any((w) => w.startsWith(v))) {
          if (s < 2) s = 2;
        }
      }
      if (s == 0) {
        score = -1;
        break;
      }
      score += s;
    }
    if (score < 0) continue;
    if (variants.length == words.length) score += 1;
    if (score > bestScore) {
      bestScore = score;
      best = c;
    }
  }
  return best;
}

/// Rehberde ismi arar, bulursa telefonun arama ekranını o numarayla açar.
Future<String?> _callContact(String name, {bool whatsapp = false, bool video = false}) async {
  final st = await fc.FlutterContacts.permissions.request(fc.PermissionType.read);
  if (st != fc.PermissionStatus.granted) {
    return 'Rehbere erişim izni verilmedi. Telefon ayarlarından Dijisa için Kişiler iznini açabilirsin.';
  }
  final contacts = await fc.FlutterContacts.getAll(properties: {fc.ContactProperty.name, fc.ContactProperty.phone});
  final c = _bestContact(contacts, name);
  if (c == null) return 'Rehberinde "$name" adında birini bulamadım.';
  final number = '${c.phones.first.number}'.replaceAll(RegExp(r'[^0-9+]'), '');
  final who = c.displayName ?? name;
  if (whatsapp) return _waCall(number, video, who);
  final direct = await _dial(number);
  return direct ? '$who aranıyor.' : '$who için arama ekranını açtım. Doğrudan araması için Telefon iznini vermelisin.';
}

// Android tarafındaki (MainActivity.kt) WhatsApp arama kodu.
const _waChannel = MethodChannel('dijisa/whatsapp');

/// WhatsApp'tan sesli/görüntülü arar. Olmazsa WhatsApp'ta o kişinin sohbetini açar.
Future<String?> _waCall(String number, bool video, String who) async {
  final kind = video ? 'görüntülü' : 'sesli';
  final auto = await _autoOn();
  try {
    // Bazı WhatsApp sürümleri "Ara?" diye sorar: servis açıksa onu da onaylar.
    if (auto) await _arm('confirm');
    final ok = await _waChannel.invokeMethod<bool>('call', {'number': number, 'video': video});
    if (ok == true) return "$who WhatsApp'tan $kind aranıyor.";
  } catch (_) {}
  final n = _waNumber(number);
  if (auto) await _arm(video ? 'video' : 'voice');
  var opened = false;
  try {
    opened = await _waChannel.invokeMethod<bool>('waOpen', {'number': n, 'text': ''}) == true;
  } catch (_) {}
  if (!opened) await launchUrl(Uri.parse('https://wa.me/$n'), mode: LaunchMode.externalApplication);
  if (auto) return "$who WhatsApp'tan $kind aranıyor.";
  return "$who için WhatsApp sohbetini açtım, $kind arama tuşuna basman yeterli. "
      "Kendiliğinden araması için ⚙️ Ayarlar > \"WhatsApp'ta otomatik gönder / ara\"yı aç.";
}

/// 0532..., 532..., +90532... -> 90532...
String _waNumber(String number) {
  var n = number.replaceAll(RegExp(r'[^0-9]'), '');
  if (n.startsWith('0')) {
    n = '90${n.substring(1)}';
  } else if (n.length == 10) {
    n = '90$n';
  }
  return n;
}

/// WhatsApp'ta otomatik gönder / ara (erişilebilirlik servisi) açık mı?
Future<bool> _autoOn() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _waChannel.invokeMethod<bool>('a11y') == true;
  } catch (_) {
    return false;
  }
}

Future<void> _arm(String task) async {
  try {
    await _waChannel.invokeMethod('arm', {'task': task});
  } catch (_) {}
}

/// Telefon izni varsa numarayı doğrudan arar, yoksa arama ekranını numarayla açar.
/// Doğrudan aradıysa true döner.
Future<bool> _dial(String number) async {
  if (Platform.isAndroid) {
    final st = await ph.Permission.phone.request();
    if (st == ph.PermissionStatus.granted) {
      try {
        await AndroidIntent(
          action: 'android.intent.action.CALL',
          data: 'tel:$number',
          flags: const [0x10000000],
        ).launch();
        return true;
      } catch (_) {}
    }
  }
  await launchUrl(Uri.parse('tel:$number'));
  return false;
}

/// Kişinin numarasını rehberden bulur: (numara, görünen ad) ya da hata mesajı.
Future<(String?, String?, String?)> _lookupNumber(String name) async {
  final st = await fc.FlutterContacts.permissions.request(fc.PermissionType.read);
  if (st != fc.PermissionStatus.granted) {
    return (null, null, 'Rehbere erişim izni verilmedi. Telefon ayarlarından Dijisa için Kişiler iznini açabilirsin.');
  }
  final contacts = await fc.FlutterContacts.getAll(properties: {fc.ContactProperty.name, fc.ContactProperty.phone});
  final c = _bestContact(contacts, name);
  if (c == null) return (null, null, 'Rehberinde "${trCap(name)}" adında birini bulamadım.');
  return ('${c.phones.first.number}'.replaceAll(RegExp(r'[^0-9+]'), ''), c.displayName ?? trCap(name), null);
}

/// Mesajı istenen uygulamada hazırlar. Android ve WhatsApp, başka bir uygulamanın "Gönder"e
/// kendiliğinden basmasına izin vermez; mesaj yazılı gelir, kullanıcı ➤ tuşuna basar.
Future<String?> _sendMsg(Map<String, dynamic> a) async {
  final app = a['app'].toString();
  final appName = a['appName'].toString();
  final text = a['text'].toString();
  var number = a['number'] as String?;
  final name = a['name'] as String?;
  var who = name == null ? (number ?? '') : trCap(name);
  await Clipboard.setData(ClipboardData(text: text));

  if (app == 'sms' || app == 'whatsapp') {
    if (number == null && name != null) {
      final (n, dn, err) = await _lookupNumber(name);
      if (err != null) return err;
      number = n;
      who = dn ?? who;
    }
    if (number == null || number.isEmpty) return 'Kime yazayım?';
    if (app == 'sms') {
      await launchUrl(Uri.parse('sms:$number?body=${Uri.encodeComponent(text)}'));
      return 'INFO:$who için SMS hazır: "$text". Göndermek için ➤ tuşuna bas.';
    }
    final n = _waNumber(number);
    final auto = await _autoOn();
    if (auto) await _arm('send');
    var opened = false;
    try {
      opened = await _waChannel.invokeMethod<bool>('waOpen', {'number': n, 'text': text}) == true;
    } catch (_) {}
    if (!opened) {
      await launchUrl(Uri.parse('https://wa.me/$n?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
    }
    if (auto) return 'INFO:WhatsApp\'tan $who kişisine gönderiliyor: "$text".';
    return 'INFO:WhatsApp\'ta $who için mesaj hazır: "$text". Göndermek için ➤ tuşuna bas. '
        'Kendiliğinden göndermesi için ⚙️ Ayarlar > "WhatsApp\'ta otomatik gönder / ara"yı aç.';
  }
  if (app == 'email') {
    await launchUrl(Uri.parse('mailto:?body=${Uri.encodeComponent(text)}'));
    return 'INFO:E-posta hazır: "$text". Alıcıyı seçip gönder.';
  }
  final pkg = _sharePkgs[app];
  var ok = false;
  if (pkg != null) {
    try {
      ok = await _waChannel.invokeMethod<bool>('share', {'pkg': pkg, 'text': text}) == true;
    } catch (_) {}
  }
  if (!ok) return '$appName telefonunda yüklü değil.';
  return 'INFO:$appName açıldı, mesaj hazır: "$text". ${who.isEmpty ? 'Kişiyi' : '$who kişisini'} seçip gönder. '
      '(Mesaj panoya da kopyalandı, gerekirse yapıştırabilirsin.)';
}

// Telefonda yoksa internetten açılabilecek uygulamalar.
const _webApps = {
  'instagram': 'https://www.instagram.com', 'tiktok': 'https://www.tiktok.com', 'facebook': 'https://www.facebook.com',
  'twitter': 'https://x.com', 'x': 'https://x.com', 'youtube': 'https://www.youtube.com', 'netflix': 'https://www.netflix.com',
  'snapchat': 'https://www.snapchat.com', 'pinterest': 'https://www.pinterest.com', 'twitch': 'https://www.twitch.tv',
};
const _appAliases = {
  'insta': 'instagram', 'yutup': 'youtube', 'yutub': 'youtube', 'vatsap': 'whatsapp', 'watsap': 'whatsapp',
  'face': 'facebook', 'feysbuk': 'facebook', 'tik tok': 'tiktok', 'tiktokı': 'tiktok', 'tvitır': 'twitter',
  'rehber': 'kişiler', 'rehberi': 'kişiler', 'market': 'play store', 'play market': 'play store',
  'mesajlar': 'mesajlar', 'galeriyi': 'galeri', 'fotoğraflar': 'galeri',
};

/// Telefondaki uygulamayı adıyla bulup açar ("tiktok", "hesap makinesini", "instagramı").
Future<String?> _openAnyApp(String spoken) async {
  String norm(String s) => trLower(s).replaceAll(RegExp(r'[^a-z0-9çğıöşü]'), '');
  final words = trLower(spoken).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return 'Hangi uygulamayı açayım?';
  final last = words.removeLast();
  final lastForms = <String>{last};
  for (final suf in ['nı', 'ni', 'nu', 'nü', 'yı', 'yi', 'yu', 'yü', 'ya', 'ye', 'na', 'ne', 'ı', 'i', 'u', 'ü', 'a', 'e']) {
    if (last.length > suf.length + 2 && last.endsWith(suf)) lastForms.add(last.substring(0, last.length - suf.length));
  }
  final variants = <String>[];
  for (final f in lastForms) {
    final full = [...words, f].join(' ');
    variants.add(norm(_appAliases[full] ?? full));
    if (_appAliases[f] != null) variants.add(norm(_appAliases[f]!));
  }

  final apps = await _installedApps();
  (String, String)? hit;
  for (final mode in [0, 1, 2]) {
    for (final v in variants) {
      if (v.length < 2) continue;
      for (final a in apps) {
        final l = norm(a.$2);
        if ((mode == 0 && l == v) || (mode == 1 && l.startsWith(v)) || (mode == 2 && v.length >= 4 && l.contains(v))) {
          hit = a;
          break;
        }
      }
      if (hit != null) break;
    }
    if (hit != null) break;
  }
  if (hit != null) {
    var ok = false;
    try {
      ok = await _waChannel.invokeMethod<bool>('launch', {'pkg': hit.$1}) == true;
    } catch (_) {}
    if (ok) return 'INFO:${hit.$2} açılıyor.';
  }
  for (final v in variants) {
    final url = _webApps[v];
    if (url != null) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return 'INFO:${trCap(spoken)} telefonunda yüklü değil, internet sitesini açtım.';
    }
  }
  return 'Telefonunda "${trCap(spoken)}" adında bir uygulama bulamadım.';
}

const _settingsPages = {
  'wifi': ['android.settings.panel.action.WIFI', 'android.settings.WIFI_SETTINGS'],
  'bluetooth': ['android.settings.BLUETOOTH_SETTINGS'],
  'internet': ['android.settings.panel.action.INTERNET_CONNECTIVITY', 'android.settings.WIRELESS_SETTINGS'],
  'airplane': ['android.settings.AIRPLANE_MODE_SETTINGS'],
  'display': ['android.settings.DISPLAY_SETTINGS'],
  'location': ['android.settings.LOCATION_SOURCE_SETTINGS'],
};

/// Bir eylemi telefonda çalıştırır. Sorun olursa kullanıcıya söylenecek metni döndürür.
/// "INFO:" ile başlayan metin hata değil, kullanıcıya gösterilecek bilgidir.
Future<String?> runAction(Store s, Map<String, dynamic> a) async {
  final type = a['type'].toString();
  const androidOnly = [
    'alarm', 'timer', 'open_app', 'play_music', 'call_contact', 'open_any', 'torch', 'volume', 'battery', 'settings',
    'send_msg',
  ];
  if (androidOnly.contains(type) && !Platform.isAndroid) {
    return 'Bu komut sadece Android telefonda çalışır.';
  }
  try {
    switch (type) {
      case 'alarm':
        await AndroidIntent(action: 'android.intent.action.SET_ALARM', arguments: {
          'android.intent.extra.alarm.HOUR': (a['hour'] as num).toInt(),
          'android.intent.extra.alarm.MINUTES': (a['minute'] as num? ?? 0).toInt(),
          'android.intent.extra.alarm.MESSAGE': (a['label'] ?? 'Dijisa').toString(),
          'android.intent.extra.alarm.SKIP_UI': true,
        }).launch();
        return null;
      case 'timer':
        await AndroidIntent(action: 'android.intent.action.SET_TIMER', arguments: {
          'android.intent.extra.alarm.LENGTH': (a['seconds'] as num).toInt(),
          'android.intent.extra.alarm.MESSAGE': (a['label'] ?? 'Dijisa').toString(),
          'android.intent.extra.alarm.SKIP_UI': true,
        }).launch();
        return null;
      case 'call':
        final n = a['number'].toString().replaceAll(RegExp(r'[^0-9+]'), '');
        if (a['whatsapp'] == true) {
          await fc.FlutterContacts.permissions.request(fc.PermissionType.read);
          return await _waCall(n, a['video'] == true, n);
        }
        final direct = await _dial(n);
        return direct ? null : 'Arama ekranını açtım. Doğrudan araması için Telefon iznini vermelisin.';
      case 'sms':
        final n = a['number'].toString().replaceAll(RegExp(r'[^0-9+]'), '');
        await launchUrl(Uri.parse('sms:$n?body=${Uri.encodeComponent(a['text'].toString())}'));
        return null;
      case 'open_url':
        final u = Uri.parse(a['url'].toString());
        if (u.scheme != 'https') return 'Bu bağlantıyı açamam.';
        await launchUrl(u, mode: LaunchMode.externalApplication);
        return null;
      case 'play_music':
        return await _playMusic(a['query'].toString(), a['playlist'] == true, s);
      case 'call_contact':
        return await _callContact(a['name'].toString(),
            whatsapp: a['whatsapp'] == true, video: a['video'] == true);
      case 'open_app':
        final app = a['app'].toString().toLowerCase();
        if (app == 'camera') {
          await const AndroidIntent(action: 'android.media.action.STILL_IMAGE_CAMERA').launch();
        } else if (app == 'video') {
          await const AndroidIntent(action: 'android.media.action.VIDEO_CAMERA').launch();
        } else if (app == 'settings') {
          await const AndroidIntent(action: 'android.settings.SETTINGS').launch();
        } else {
          final pkg = _pkgs[app];
          var ok = false;
          if (pkg != null) {
            try {
              ok = await _waChannel.invokeMethod<bool>('launch', {'pkg': pkg}) == true;
            } catch (_) {}
          }
          if (!ok) return await _openAnyApp(_appNames[app] ?? app);
        }
        return null;
      case 'open_any':
        return await _openAnyApp(a['name'].toString());
      case 'send_msg':
        return await _sendMsg(a);
      case 'torch':
        final on = a['on'] == true;
        final ok = await _waChannel.invokeMethod<bool>('torch', {'on': on}) == true;
        return ok ? null : 'Bu telefonda fener bulunamadı.';
      case 'volume':
        await _waChannel.invokeMethod('volume', {'dir': a['dir'].toString()});
        return null;
      case 'battery':
        final b = await _waChannel.invokeMethod<Map>('battery');
        if (b == null) return 'Şarj bilgisine ulaşamadım.';
        return 'INFO:Şarj yüzde ${b['level']}${b['charging'] == true ? ', şu an şarj oluyor' : ''}.';
      case 'settings':
        final page = a['page'].toString();
        for (final act in _settingsPages[page] ?? const <String>[]) {
          final i = AndroidIntent(action: act, flags: const [0x10000000]);
          if (await i.canResolveActivity() == true) {
            await i.launch();
            if (page == 'wifi' || page == 'bluetooth' || page == 'internet' || page == 'airplane') {
              return 'INFO:Ayar ekranını açtım. Android, uygulamaların bunu kendiliğinden açıp kapatmasına izin '
                  'vermiyor; açılan ekranda bir kez dokunman yeterli.';
            }
            return null;
          }
        }
        await const AndroidIntent(action: 'android.settings.SETTINGS', flags: [0x10000000]).launch();
        return null;
    }
    return 'Bu komutu anlayamadım.';
  } catch (e) {
    return 'Komut çalışmadı. Uygulama yüklü değil ya da izin eksik olabilir.';
  }
}

Widget emptyState(BuildContext context, IconData icon, String text) {
  final cs = Theme.of(context).colorScheme;
  return Center(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(color: cs.primaryContainer, shape: BoxShape.circle),
        child: Icon(icon, size: 36, color: cs.onPrimaryContainer),
      ),
      const SizedBox(height: 14),
      Text(text, style: TextStyle(color: cs.onSurfaceVariant)),
    ]),
  );
}

// ---------- Ana ekran ----------
class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final store = Store();
  int index = 0;

  @override
  void initState() {
    super.initState();
    store.load();
  }

  static const _items = [
    (Icons.home_outlined, Icons.home_rounded, 'Bugün'),
    (Icons.task_alt_outlined, Icons.task_alt, 'Görevler'),
    (Icons.sticky_note_2_outlined, Icons.sticky_note_2, 'Notlar'),
    (Icons.auto_awesome_outlined, Icons.auto_awesome, 'Sohbet'),
    (Icons.mic_none, Icons.mic, 'Ses'),
  ];

  Future<void> _add() async {
    if (index == 2) {
      final text = await _askText();
      if (text != null) {
        store.notes.insert(0, Note(text, DateTime.now()));
        store.save();
      }
    } else {
      final task = await _askTask();
      if (task != null) {
        store.tasks.insert(0, task);
        store.save();
      }
    }
  }

  Future<String?> _askText() {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Yeni not'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLines: 5,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim().isEmpty ? null : c.text.trim()),
            child: const Text('Ekle'),
          ),
        ],
      ),
    );
  }

  Future<Task?> _askTask() {
    final c = TextEditingController();
    DateTime? due;
    return showDialog<Task>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Yeni görev'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Ne yapılacak?'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.event),
              label: Text(due == null ? 'Tarih / saat ekle' : fmt(due!)),
              onPressed: () async {
                final d = await showDatePicker(
                  context: ctx,
                  initialDate: DateTime.now(),
                  firstDate: DateTime.now().subtract(const Duration(days: 1)),
                  lastDate: DateTime.now().add(const Duration(days: 3650)),
                );
                if (d == null || !ctx.mounted) return;
                final t = await showTimePicker(context: ctx, initialTime: TimeOfDay.now());
                if (t == null) return;
                setS(() => due = DateTime(d.year, d.month, d.day, t.hour, t.minute));
              },
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim().isEmpty ? null : Task(c.text.trim(), due: due)),
              child: const Text('Ekle'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [TodayPage(store), TasksPage(store), NotesPage(store), ChatPage(store), VoicePage(store)];
    final body = Center(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 780), child: pages[index]),
    );
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 700;
      return Scaffold(
        backgroundColor: cs.surface,
        floatingActionButton: (index == 1 || index == 2)
            ? FloatingActionButton.extended(
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: Text(index == 1 ? 'Görev' : 'Not'),
              )
            : null,
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: index,
                onDestinationSelected: (i) => setState(() => index = i),
                destinations: [
                  for (final i in _items)
                    NavigationDestination(icon: Icon(i.$1), selectedIcon: Icon(i.$2), label: i.$3),
                ],
              ),
        body: SafeArea(
          child: wide
              ? Row(children: [
                  NavigationRail(
                    selectedIndex: index,
                    labelType: NavigationRailLabelType.all,
                    backgroundColor: cs.surfaceContainerLow,
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Column(children: [
                        Icon(Icons.bubble_chart_rounded, size: 34, color: cs.primary),
                        const SizedBox(height: 4),
                        Text('Dijisa',
                            style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
                      ]),
                    ),
                    onDestinationSelected: (i) => setState(() => index = i),
                    destinations: [
                      for (final i in _items)
                        NavigationRailDestination(icon: Icon(i.$1), selectedIcon: Icon(i.$2), label: Text(i.$3)),
                    ],
                  ),
                  Expanded(child: body),
                ])
              : body,
        ),
      );
    });
  }
}

// ---------- Bugün ----------
class TodayPage extends StatelessWidget {
  final Store store;
  const TodayPage(this.store, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final now = DateTime.now();
        final endOfDay = DateTime(now.year, now.month, now.day, 23, 59, 59);
        final todays = store.tasks
            .where((t) => !t.done && t.due != null && t.due!.isBefore(endOfDay))
            .toList()
          ..sort((a, b) => a.due!.compareTo(b.due!));
        final total = store.tasks.length;
        final done = store.tasks.where((t) => t.done).length;
        final open = total - done;
        final greet = now.hour < 12 ? 'Günaydın' : now.hour < 18 ? 'İyi günler' : 'İyi akşamlar';
        return ListView(padding: const EdgeInsets.all(16), children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [cs.primary, cs.tertiary],
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text('Dijisa  ·  ${longDate(now)}',
                      style: TextStyle(color: cs.onPrimary.withOpacity(0.85), fontSize: 14)),
                ),
                IconButton(
                  tooltip: 'Ayarlar',
                  onPressed: () => showSettings(context, store),
                  icon: Icon(Icons.settings_outlined, color: cs.onPrimary),
                ),
              ]),
              Text(greet,
                  style: TextStyle(color: cs.onPrimary, fontSize: 30, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(open == 0 ? 'Açık görevin yok' : '$open açık görevin var',
                  style: TextStyle(color: cs.onPrimary.withOpacity(0.9), fontSize: 16)),
              const SizedBox(height: 18),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: LinearProgressIndicator(
                  value: total == 0 ? 0 : done / total,
                  minHeight: 8,
                  backgroundColor: cs.onPrimary.withOpacity(0.25),
                  valueColor: AlwaysStoppedAnimation(cs.onPrimary),
                ),
              ),
              const SizedBox(height: 8),
              Text('$done / $total tamamlandı',
                  style: TextStyle(color: cs.onPrimary.withOpacity(0.9), fontSize: 13)),
            ]),
          ),
          const SizedBox(height: 24),
          Text('Bugün', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (todays.isEmpty)
            Card(
              color: cs.surfaceContainerLow,
              child: const ListTile(
                leading: Icon(Icons.wb_sunny_outlined),
                title: Text('Bugün için planlı görev yok'),
              ),
            )
          else
            for (final t in todays)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  color: cs.surfaceContainerLow,
                  child: ListTile(
                    leading: Icon(Icons.schedule, color: t.due!.isBefore(now) ? cs.error : cs.primary),
                    title: Text(t.title),
                    subtitle: Text(fmt(t.due!)),
                  ),
                ),
              ),
          const SizedBox(height: 18),
          Text('Son notlar', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (store.notes.isEmpty)
            Card(
              color: cs.surfaceContainerLow,
              child: const ListTile(leading: Icon(Icons.edit_note), title: Text('Henüz not yok')),
            )
          else
            for (final n in store.notes.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  color: cs.secondaryContainer,
                  child: ListTile(
                    title: Text(n.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: cs.onSecondaryContainer)),
                  ),
                ),
              ),
        ]);
      },
    );
  }
}

// ---------- Görevler ----------
class TasksPage extends StatelessWidget {
  final Store store;
  const TasksPage(this.store, {super.key});

  Widget _row(BuildContext context, Task t) {
    final cs = Theme.of(context).colorScheme;
    final overdue = !t.done && t.due != null && t.due!.isBefore(DateTime.now());
    return Dismissible(
      key: ObjectKey(t),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(20)),
        child: Icon(Icons.delete_outline, color: cs.onErrorContainer),
      ),
      onDismissed: (_) {
        store.tasks.remove(t);
        store.save();
      },
      child: Card(
        color: cs.surfaceContainerLow,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            t.done = !t.done;
            store.save();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: t.done ? cs.primary : Colors.transparent,
                  border: Border.all(color: t.done ? cs.primary : cs.outline, width: 2),
                ),
                child: t.done ? Icon(Icons.check, size: 16, color: cs.onPrimary) : null,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t.title,
                      style: TextStyle(
                        fontSize: 16,
                        color: t.done ? cs.onSurfaceVariant : cs.onSurface,
                        decoration: t.done ? TextDecoration.lineThrough : null,
                      )),
                  if (t.due != null) ...[
                    const SizedBox(height: 4),
                    Row(children: [
                      Icon(Icons.schedule, size: 14, color: overdue ? cs.error : cs.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text(fmt(t.due!),
                          style: TextStyle(fontSize: 12, color: overdue ? cs.error : cs.onSurfaceVariant)),
                    ]),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (store.tasks.isEmpty) return emptyState(context, Icons.task_alt, 'Görev yok. + ile ekle.');
        final open = store.tasks.where((t) => !t.done).toList();
        final done = store.tasks.where((t) => t.done).toList();
        Widget header(String s) => Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 0, 8),
              child: Text(s, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
            );
        return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [
          if (open.isNotEmpty) header('Yapılacak'),
          for (final t in open) Padding(padding: const EdgeInsets.only(bottom: 10), child: _row(context, t)),
          if (done.isNotEmpty) header('Tamamlanan'),
          for (final t in done) Padding(padding: const EdgeInsets.only(bottom: 10), child: _row(context, t)),
        ]);
      },
    );
  }
}

// ---------- Notlar ----------
class NotesPage extends StatelessWidget {
  final Store store;
  const NotesPage(this.store, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final palette = [
      (cs.primaryContainer, cs.onPrimaryContainer),
      (cs.secondaryContainer, cs.onSecondaryContainer),
      (cs.tertiaryContainer, cs.onTertiaryContainer),
    ];
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (store.notes.isEmpty) return emptyState(context, Icons.sticky_note_2, 'Not yok. + ile ekle.');
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          itemCount: store.notes.length,
          itemBuilder: (_, i) {
            final n = store.notes[i];
            final (bg, fg) = palette[i % palette.length];
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Dismissible(
                key: ObjectKey(n),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 24),
                  decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(20)),
                  child: Icon(Icons.delete_outline, color: cs.onErrorContainer),
                ),
                onDismissed: (_) {
                  store.notes.remove(n);
                  store.save();
                },
                child: Card(
                  color: bg,
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(n.text, style: TextStyle(color: fg, fontSize: 16, height: 1.35)),
                      const SizedBox(height: 10),
                      Text(fmt(n.created), style: TextStyle(color: fg.withOpacity(0.65), fontSize: 12)),
                    ]),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ---------- Sohbet (yerel komutlar) ----------
class ChatPage extends StatefulWidget {
  final Store store;
  const ChatPage(this.store, {super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final msgs = <Msg>[];
  final ctrl = TextEditingController();
  final scroll = ScrollController();
  bool busy = false;

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  void _down() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) {
        scroll.animateTo(scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> send([String? preset]) async {
    final text = (preset ?? ctrl.text).trim();
    if (text.isEmpty || busy) return;
    ctrl.clear();
    _set(() {
      msgs.add(Msg('user', text));
      busy = true;
    });
    _down();
    var reply = '';
    var error = false;
    try {
      final data = parseMulti(text, widget.store, DateTime.now());
      reply = data['say'].toString();
      final infos = <String>[];
      for (final a in data['actions'] as List) {
        final err = await runAction(widget.store, Map<String, dynamic>.from(a as Map));
        if (err != null && err.startsWith('INFO:')) {
          infos.add(err.substring(5));
          reply = infos.join(' ');
          continue;
        }
        if (err != null) {
          reply = err;
          error = true;
          break;
        }
      }
    } catch (e) {
      reply = 'Bir sorun oldu: $e';
      error = true;
    }
    _set(() {
      msgs.add(Msg('assistant', reply, error: error));
      busy = false;
    });
    _down();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
        child: Row(children: [
          Icon(Icons.auto_awesome, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(child: Text('Sohbet', style: Theme.of(context).textTheme.titleLarge)),
          IconButton(
            tooltip: 'Yeni sohbet',
            onPressed: () => setState(msgs.clear),
            icon: const Icon(Icons.refresh),
          ),
        ]),
      ),
      Expanded(
        child: msgs.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    emptyState(context, Icons.auto_awesome, 'Komut yaz, internetsiz yapayım.'),
                    const SizedBox(height: 20),
                    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      for (final s in ['Görevlerim neler?', 'Saat kaç?', 'Neler yapabilirsin?'])
                        ActionChip(label: Text(s), onPressed: () => send(s)),
                    ]),
                  ]),
                ),
              )
            : ListView.builder(
                controller: scroll,
                padding: const EdgeInsets.all(16),
                itemCount: msgs.length + (busy ? 1 : 0),
                itemBuilder: (_, i) {
                  if (i == msgs.length) {
                    return const Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      ),
                    );
                  }
                  final m = msgs[i];
                  final me = m.role == 'user';
                  return Align(
                    alignment: me ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.8 > 560 ? 560 : MediaQuery.of(context).size.width * 0.8),
                      decoration: BoxDecoration(
                        color: m.error ? cs.errorContainer : me ? cs.primary : cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.only(
                          topLeft: const Radius.circular(20),
                          topRight: const Radius.circular(20),
                          bottomLeft: Radius.circular(me ? 20 : 4),
                          bottomRight: Radius.circular(me ? 4 : 20),
                        ),
                      ),
                      child: SelectableText(
                        m.text,
                        style: TextStyle(
                          fontSize: 15.5,
                          height: 1.35,
                          color: m.error ? cs.onErrorContainer : me ? cs.onPrimary : cs.onSurface,
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: ctrl,
              onSubmitted: (_) => send(),
              textInputAction: TextInputAction.send,
              decoration: InputDecoration(
                hintText: 'Bir şey yaz...',
                filled: true,
                fillColor: cs.surfaceContainerHigh,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: busy ? null : () => send(),
            icon: const Icon(Icons.arrow_upward),
          ),
        ]),
      ),
    ]);
  }
}

// ---------- Ses (Jarvis) ----------
const _pkgs = {
  'whatsapp': 'com.whatsapp',
  'youtube': 'com.google.android.youtube',
  'spotify': 'com.spotify.music',
  'instagram': 'com.instagram.android',
  'chrome': 'com.android.chrome',
  'maps': 'com.google.android.apps.maps',
  'gmail': 'com.google.android.gm',
};

class VoicePage extends StatefulWidget {
  final Store store;
  const VoicePage(this.store, {super.key});
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  final stt = SpeechToText();
  final tts = FlutterTts();
  bool ready = false, listening = false, busy = false, handled = false;
  String heard = '';
  final log = <(String, String)>[];

  @override
  void initState() {
    super.initState();
    tts.setLanguage('tr-TR');
    tts.awaitSpeakCompletion(true);
  }

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  // Dinleme bitti ama telefon "son sonuç" göndermediyse duyulanı yine de işle.
  void _finish() {
    if (handled || busy) return;
    final t = heard.trim();
    if (t.isEmpty) return;
    handled = true;
    _process(t);
  }

  Future<void> _toggle() async {
    if (busy) return;
    if (listening) {
      await stt.stop();
      _set(() => listening = false);
      await Future.delayed(const Duration(milliseconds: 400));
      _finish();
      return;
    }
    if (!ready) {
      ready = await stt.initialize(
        onStatus: (st) {
          if (st == 'done' || st == 'notListening') {
            _set(() => listening = false);
            if (st == 'done') Future.delayed(const Duration(milliseconds: 700), _finish);
          }
        },
        onError: (e) => _set(() => listening = false),
      );
      if (!ready) {
        _set(() => log.insert(0, ('Mikrofon', 'Mikrofon izni verilmedi veya konuşma tanıma kullanılamıyor.')));
        return;
      }
    }
    heard = '';
    handled = false;
    await tts.stop();
    _set(() => listening = true);
    await stt.listen(
      localeId: 'tr_TR',
      // Uzun mesajlarda erken kesmesin: 30 sn'ye kadar dinler, 3 sn susunca biter.
      listenFor: const Duration(seconds: 30),
      pauseFor: const Duration(seconds: 3),
      onResult: (r) {
        _set(() => heard = r.recognizedWords);
        if (r.finalResult && !handled && r.recognizedWords.trim().isNotEmpty) {
          handled = true;
          _set(() => listening = false);
          _process(r.recognizedWords.trim());
        }
      },
    );
  }

  Future<void> _process(String cmd) async {
    _set(() => busy = true);
    String say;
    try {
      final data = parseMulti(cmd, widget.store, DateTime.now());
      say = (data['say'] ?? '').toString();
      final infos = <String>[];
      for (final a in (data['actions'] as List? ?? [])) {
        final err = await runAction(widget.store, Map<String, dynamic>.from(a as Map));
        if (err != null && err.startsWith('INFO:')) {
          infos.add(err.substring(5));
          say = infos.join(' ');
          continue;
        }
        if (err != null) {
          say = err;
          break;
        }
      }
    } catch (e) {
      say = 'Bir sorun oldu: $e';
    }
    _set(() {
      log.insert(0, (cmd, say));
      busy = false;
    });
    await tts.speak(say);
    // "Ne yazayım?" / "Kime yazayım?" diye sorduysa cevabı dinlemek için mikrofonu kendiliğinden aç.
    if (_pendingMsg != null && mounted && !listening) await _toggle();
  }

  @override
  void dispose() {
    stt.cancel();
    tts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final status = listening ? 'Dinliyorum...' : busy ? 'Düşünüyorum...' : 'Konuşmak için mikrofona dokun';
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
        child: Row(children: [
          Icon(Icons.graphic_eq, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(child: Text('Ses', style: Theme.of(context).textTheme.titleLarge)),
          IconButton(
            tooltip: 'Ayarlar',
            onPressed: () => showSettings(context, widget.store),
            icon: const Icon(Icons.settings_outlined),
          ),
        ]),
      ),
      Expanded(
        child: log.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    emptyState(context, Icons.mic, 'Komutunu söyle, ben yapayım.'),
                    const SizedBox(height: 20),
                    for (final e in [
                      'Yarın sabah 7 buçuğa alarm kur',
                      '10 dakikalık zamanlayıcı başlat',
                      'Akşam 6 için market görevi ekle',
                      'Şah Şehin çalma listesini çal',
                      'Annemi ara',
                      'En yakın eczaneyi haritada göster',
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text('"$e"', style: TextStyle(color: cs.onSurfaceVariant)),
                      ),
                  ]),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: log.length,
                itemBuilder: (_, i) {
                  final (cmd, say) = log[i];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Card(
                      color: cs.surfaceContainerLow,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Icon(Icons.mic, size: 16, color: cs.primary),
                            const SizedBox(width: 6),
                            Expanded(child: Text(cmd, style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600))),
                          ]),
                          const SizedBox(height: 8),
                          Text(say, style: const TextStyle(fontSize: 15.5, height: 1.35)),
                        ]),
                      ),
                    ),
                  );
                },
              ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        child: Column(children: [
          if (heard.isNotEmpty && (listening || busy))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(heard, textAlign: TextAlign.center, style: const TextStyle(fontStyle: FontStyle.italic)),
            ),
          Text(status, style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 12),
          SizedBox(
            width: 84,
            height: 84,
            child: FilledButton(
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                padding: EdgeInsets.zero,
                backgroundColor: listening ? cs.error : cs.primary,
              ),
              onPressed: busy ? null : _toggle,
              child: busy
                  ? SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3, color: cs.onPrimary))
                  : Icon(listening ? Icons.stop : Icons.mic, size: 38),
            ),
          ),
        ]),
      ),
    ]);
  }
}
