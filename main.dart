import 'dart:convert';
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

Future<void> showKeyDialog(BuildContext context, Store store) {
  final c = TextEditingController(text: store.apiKey);
  return showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Claude API anahtarı'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(
          controller: c,
          obscureText: true,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'sk-ant-...'),
        ),
        const SizedBox(height: 10),
        Text('Anahtarı console.anthropic.com adresinden alabilirsin. Yalnızca bu cihazda saklanır.',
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
    final pages = [TodayPage(store), TasksPage(store), NotesPage(store), ChatPage(store)];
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
                  tooltip: 'Claude API anahtarı',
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

// ---------- Sohbet (Claude) ----------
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
      final res = await http
          .post(
            Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: {
              'content-type': 'application/json',
              'x-api-key': s.apiKey,
              'anthropic-version': '2023-06-01',
            },
            body: jsonEncode({
              'model': 'claude-sonnet-5-5',
              'max_tokens': 1024,
              'system': _system(),
              'messages': history,
            }),
          )
          .timeout(const Duration(seconds: 60));
      final data = jsonDecode(utf8.decode(res.bodyBytes));
      if (res.statusCode != 200) throw data['error']?['message'] ?? 'Hata ${res.statusCode}';
      final reply = (data['content'] as List).where((b) => b['type'] == 'text').map((b) => b['text']).join('\n');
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
            tooltip: 'Claude API anahtarı',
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
