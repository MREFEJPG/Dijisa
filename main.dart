import 'dart:convert';
import 'dart:io' show Platform;
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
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
  String apiKey = '';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    tasks = (jsonDecode(p.getString('tasks') ?? '[]') as List).map((e) => Task.fromJson(e)).toList();
    notes = (jsonDecode(p.getString('notes') ?? '[]') as List).map((e) => Note.fromJson(e)).toList();
    apiKey = p.getString('apikey') ?? '';
    notifyListeners();
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('tasks', jsonEncode(tasks.map((e) => e.toJson()).toList()));
    await p.setString('notes', jsonEncode(notes.map((e) => e.toJson()).toList()));
    await p.setString('apikey', apiKey);
    notifyListeners();
  }
}

String two(int n) => n.toString().padLeft(2, '0');
String fmt(DateTime d) => '${two(d.day)}.${two(d.month)}.${d.year}  ${two(d.hour)}:${two(d.minute)}';
const _months = ['Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', 'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık'];
const _days = ['Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi', 'Pazar'];
String longDate(DateTime d) => '${d.day} ${_months[d.month - 1]}, ${_days[d.weekday - 1]}';

// ---------- Yapay zeka (Google Gemini, ücretsiz katman) ----------
// Model adını değiştirmek istersen sadece burayı düzenle.
const geminiModel = 'gemini-3.6-flash';

/// Gemini'ye istek atar ve cevap metnini döndürür.
/// [history] öğeleri: {'role': 'user' | 'assistant', 'content': '...'}
Future<String> askAI({
  required String apiKey,
  required String system,
  required List<Map<String, String>> history,
  int maxTokens = 1024,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final res = await http
      .post(
        Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$geminiModel:generateContent'),
        headers: {
          'content-type': 'application/json',
          'x-goog-api-key': apiKey,
        },
        body: jsonEncode({
          'system_instruction': {
            'parts': [
              {'text': system}
            ]
          },
          'contents': history
              .map((m) => {
                    'role': m['role'] == 'assistant' ? 'model' : 'user',
                    'parts': [
                      {'text': m['content']}
                    ],
                  })
              .toList(),
          'generationConfig': {'maxOutputTokens': maxTokens},
        }),
      )
      .timeout(timeout);
  final data = jsonDecode(utf8.decode(res.bodyBytes));
  if (res.statusCode == 429) {
    throw 'Ücretsiz kullanım sınırı doldu, biraz sonra tekrar dene.';
  }
  if (res.statusCode != 200) throw data['error']?['message'] ?? 'Hata ${res.statusCode}';
  final candidates = data['candidates'] as List?;
  if (candidates == null || candidates.isEmpty) throw 'Boş cevap geldi.';
  final parts = (candidates.first['content']?['parts'] as List?) ?? [];
  return parts.map((p) => p['text'] ?? '').join('\n').trim();
}

Future<void> showKeyDialog(BuildContext context, Store store) {
  final c = TextEditingController(text: store.apiKey);
  return showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Gemini API anahtarı'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(
          controller: c,
          obscureText: true,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'AIza...'),
        ),
        const SizedBox(height: 10),
        Text('Ücretsiz anahtarı aistudio.google.com adresinden "Get API key" ile alabilirsin. Yalnızca bu cihazda saklanır.',
            style: Theme.of(ctx).textTheme.bodySmall),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Kapat')),
        FilledButton(
          onPressed: () {
            store.apiKey = c.text.trim();
            store.save();
            Navigator.pop(ctx);
          },
          child: const Text('Kaydet'),
        ),
      ],
    ),
  );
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
                  tooltip: 'Gemini API anahtarı',
                  onPressed: () => showKeyDialog(context, store),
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

// ---------- Sohbet (Gemini) ----------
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

  String _system() {
    final s = widget.store;
    final open = s.tasks.where((t) => !t.done).map((t) => '- ${t.title}${t.due == null ? '' : ' (${fmt(t.due!)})'}').join('\n');
    final notes = s.notes.take(10).map((n) => '- ${n.text.length > 200 ? n.text.substring(0, 200) : n.text}').join('\n');
    return 'Sen Dijisa, kullanıcının kişisel dijital asistanısın. Kısa, net ve samimi Türkçe cevap ver. '
        'Şu an: ${fmt(DateTime.now())}.\n\nAçık görevler:\n${open.isEmpty ? '(yok)' : open}\n\n'
        'Son notlar:\n${notes.isEmpty ? '(yok)' : notes}';
  }

  Future<void> send([String? preset]) async {
    final text = (preset ?? ctrl.text).trim();
    if (text.isEmpty || busy) return;
    final s = widget.store;
    if (s.apiKey.isEmpty) {
      await showKeyDialog(context, s);
      if (!mounted || s.apiKey.isEmpty) return;
    }
    ctrl.clear();
    _set(() {
      msgs.add(Msg('user', text));
      busy = true;
    });
    _down();
    try {
      final history = msgs.where((m) => !m.error).map((m) => {'role': m.role, 'content': m.text}).toList();
      final reply = await askAI(apiKey: s.apiKey, system: _system(), history: history);
      _set(() => msgs.add(Msg('assistant', reply)));
    } catch (e) {
      _set(() => msgs.add(Msg('assistant', 'Bir sorun oldu: $e', error: true)));
    } finally {
      _set(() => busy = false);
      _down();
    }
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
          IconButton(
            tooltip: 'Gemini API anahtarı',
            onPressed: () => showKeyDialog(context, widget.store),
            icon: const Icon(Icons.settings_outlined),
          ),
        ]),
      ),
      Expanded(
        child: msgs.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    emptyState(context, Icons.auto_awesome, 'Görev ve notlarını biliyorum. Ne yapalım?'),
                    const SizedBox(height: 20),
                    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      for (final s in ['Bugünümü planla', 'Görevlerimi önceliklendir', 'Notlarımı özetle'])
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
  }

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  Future<void> _toggle() async {
    if (busy) return;
    if (listening) {
      await stt.stop();
      _set(() => listening = false);
      return;
    }
    final s = widget.store;
    if (s.apiKey.isEmpty) {
      await showKeyDialog(context, s);
      if (!mounted || s.apiKey.isEmpty) return;
    }
    if (!ready) {
      ready = await stt.initialize(
        onStatus: (st) {
          if (st == 'done' || st == 'notListening') _set(() => listening = false);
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

  Future<Map<String, dynamic>> _askAI(String cmd) async {
    final s = widget.store;
    final now = DateTime.now();
    final open = s.tasks.where((t) => !t.done).map((t) => '- ${t.title}').join('\n');
    final system = '''Sen Dijisa, Türkçe konuşan sesli bir asistansın. Kullanıcının komutunu eyleme çevir.
Şu an: ${now.toIso8601String()} (${_days[now.weekday - 1]}).
SADECE geçerli JSON döndür, başka hiçbir şey yazma, markdown kullanma:
{"say":"sesli söylenecek kısa Türkçe cevap","actions":[...]}
Eylem türleri:
{"type":"add_task","title":"...","due":"2026-12-19T09:00:00 ya da null"}
{"type":"add_note","text":"..."}
{"type":"alarm","hour":7,"minute":30,"label":"..."}
{"type":"timer","seconds":300,"label":"..."}
{"type":"call","number":"05xxxxxxxxx"}
{"type":"sms","number":"05xxxxxxxxx","text":"..."}
{"type":"open_app","app":"whatsapp|youtube|spotify|instagram|chrome|maps|gmail|camera|settings"}
{"type":"open_url","url":"https://..."}
Kurallar: Müzik için https://www.youtube.com/results?search_query=SORGU, harita için https://www.google.com/maps/search/?api=1&query=SORGU, web araması için https://www.google.com/search?q=SORGU kullan (SORGU URL kodlu olsun). Arama veya SMS için numara verilmediyse actions boş bırak ve say ile numarayı sor. Sohbet ya da soru ise actions boş, say ile kısa cevap ver. say en fazla iki cümle olsun.
Açık görevler:
${open.isEmpty ? '(yok)' : open}''';
    final txt = await askAI(
      apiKey: s.apiKey,
      system: system,
      history: [
        {'role': 'user', 'content': cmd}
      ],
      maxTokens: 600,
      timeout: const Duration(seconds: 45),
    );
    final i = txt.indexOf('{'), j = txt.lastIndexOf('}');
    if (i < 0 || j < i) return {'say': txt, 'actions': []};
    return jsonDecode(txt.substring(i, j + 1)) as Map<String, dynamic>;
  }

  Future<String?> _run(Map<String, dynamic> a) async {
    final s = widget.store;
    final type = a['type'].toString();
    const androidOnly = ['alarm', 'timer', 'open_app'];
    if (androidOnly.contains(type) && !Platform.isAndroid) {
      return 'Bu komut sadece Android telefonda çalışır.';
    }
    try {
      switch (type) {
        case 'add_task':
          s.tasks.insert(
              0,
              Task(a['title'].toString(),
                  due: a['due'] == null ? null : DateTime.tryParse(a['due'].toString())));
          await s.save();
          return null;
        case 'add_note':
          s.notes.insert(0, Note(a['text'].toString(), DateTime.now()));
          await s.save();
          return null;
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
          await launchUrl(Uri.parse('tel:$n'));
          return null;
        case 'sms':
          final n = a['number'].toString().replaceAll(RegExp(r'[^0-9+]'), '');
          await launchUrl(Uri.parse('sms:$n?body=${Uri.encodeComponent(a['text'].toString())}'));
          return null;
        case 'open_url':
          final u = Uri.parse(a['url'].toString());
          if (u.scheme != 'https') return 'Bu bağlantıyı açamam.';
          await launchUrl(u, mode: LaunchMode.externalApplication);
          return null;
        case 'open_app':
          final app = a['app'].toString().toLowerCase();
          if (app == 'camera') {
            await const AndroidIntent(action: 'android.media.action.STILL_IMAGE_CAMERA').launch();
          } else if (app == 'settings') {
            await const AndroidIntent(action: 'android.settings.SETTINGS').launch();
          } else {
            final pkg = _pkgs[app];
            if (pkg == null) return 'Bu uygulamayı tanımıyorum.';
            await AndroidIntent(
              action: 'android.intent.action.MAIN',
              category: 'android.intent.category.LAUNCHER',
              package: pkg,
              flags: const [0x10000000],
            ).launch();
          }
          return null;
      }
      return 'Bu komutu anlayamadım.';
    } catch (e) {
      return 'Komut çalışmadı. Uygulama yüklü değil ya da izin eksik olabilir.';
    }
  }

  Future<void> _process(String cmd) async {
    _set(() => busy = true);
    String say;
    try {
      final data = await _askAI(cmd);
      say = (data['say'] ?? '').toString();
      for (final a in (data['actions'] as List? ?? [])) {
        final err = await _run(Map<String, dynamic>.from(a));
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
            tooltip: 'Gemini API anahtarı',
            onPressed: () => showKeyDialog(context, widget.store),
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
                      'YouTube\'da lofi müzik aç',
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
