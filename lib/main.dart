import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

late SharedPreferences prefs;
late Directory vault;
final S = Store(); // lazy: created after prefs is ready

bool isVid(String p) =>
    RegExp(r'\.(mp4|mov|mkv|avi|webm|3gp)$', caseSensitive: false).hasMatch(p);
String nameOf(File f) => f.path.split('/').last;

class Store extends ChangeNotifier {
  List<String> icons = prefs.getStringList('icons') ?? ['❤️', '🔥', '😍'];
  List<Map<String, dynamic>> events =
      (jsonDecode(prefs.getString('ev') ?? '[]') as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
  List<File> files = [];

  void _persist() {
    prefs.setStringList('icons', icons);
    prefs.setString('ev', jsonEncode(events));
  }

  void load() {
    files = vault.listSync().whereType<File>().toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    notifyListeners();
  }

  Future<void> import() async {
    final picked = await ImagePicker().pickMultipleMedia();
    for (final x in picked) {
      await File(x.path).copy(
          '${vault.path}/${DateTime.now().microsecondsSinceEpoch}_${x.name}');
    }
    load();
  }

  void remove(File f) {
    f.deleteSync();
    load();
  }

  void addIcon(String s) {
    if (s.isNotEmpty && !icons.contains(s)) {
      icons.add(s);
      _persist();
      notifyListeners();
    }
  }

  void removeIcon(String s) {
    icons.remove(s);
    _persist();
    notifyListeners();
  }

  // icon == '' means "a view"
  void log(String media, String icon) {
    events.add({'m': media, 'i': icon, 't': DateTime.now().millisecondsSinceEpoch});
    _persist();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  vault = Directory('${(await getApplicationDocumentsDirectory()).path}/vault')
    ..createSync(recursive: true);
  S.load();
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(useMaterial3: true),
    builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
    home: const Home(),
  ));
}

class Home extends StatelessWidget {
  const Home({super.key});

  @override
  Widget build(BuildContext context) {
    void go(Widget p) => Navigator.push(context, MaterialPageRoute(builder: (_) => p));
    return Scaffold(
      appBar: AppBar(title: const Text('الخزنة'), actions: [
        IconButton(icon: const Icon(Icons.bar_chart), onPressed: () => go(const StatsPage())),
        IconButton(icon: const Icon(Icons.settings), onPressed: () => go(const SettingsPage())),
      ]),
      floatingActionButton:
          FloatingActionButton(onPressed: S.import, child: const Icon(Icons.add)),
      body: ListenableBuilder(
        listenable: S,
        builder: (_, __) => S.files.isEmpty
            ? const Center(child: Text('اضغط + لإضافة صور وفديوات'))
            : GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
                itemCount: S.files.length,
                itemBuilder: (_, i) {
                  final f = S.files[i];
                  return GestureDetector(
                    onTap: () => go(Viewer(f)),
                    onLongPress: () => showDialog(
                      context: context,
                      builder: (d) => AlertDialog(
                        title: const Text('حذف من الخزنة؟'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(d), child: const Text('لا')),
                          TextButton(
                              onPressed: () {
                                Navigator.pop(d);
                                S.remove(f);
                              },
                              child: const Text('حذف')),
                        ],
                      ),
                    ),
                    child: isVid(f.path)
                        ? Container(
                            color: Colors.white12,
                            child: const Icon(Icons.play_circle, size: 40))
                        : Image.file(f, fit: BoxFit.cover, cacheWidth: 300),
                  );
                },
              ),
      ),
    );
  }
}

class Viewer extends StatefulWidget {
  final File f;
  const Viewer(this.f, {super.key});
  @override
  State<Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<Viewer> {
  VideoPlayerController? c;

  @override
  void initState() {
    super.initState();
    S.log(nameOf(widget.f), '');
    if (isVid(widget.f.path)) {
      c = VideoPlayerController.file(widget.f)
        ..initialize().then((_) {
          if (mounted) {
            setState(() {});
            c!.play();
          }
        });
    }
  }

  @override
  void dispose() {
    c?.dispose();
    super.dispose();
  }

  Future<void> _exit() async {
    c?.pause();
    if (S.icons.isNotEmpty) {
      final hits = <String, int>{};
      await showModalBottomSheet(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, set) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  const Text('شلون كان؟', style: TextStyle(fontSize: 18)),
                  const Spacer(),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ]),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final i in S.icons)
                    InkWell(
                      onTap: () {
                        S.log(nameOf(widget.f), i);
                        set(() => hits[i] = (hits[i] ?? 0) + 1);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Badge(
                          label: Text('${hits[i] ?? 0}'),
                          isLabelVisible: (hits[i] ?? 0) > 0,
                          child: Text(i, style: const TextStyle(fontSize: 36)),
                        ),
                      ),
                    ),
                ]),
              ]),
            ),
          ),
        ),
      );
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final v = c;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: _exit),
        ),
        body: Center(
          child: v == null
              ? InteractiveViewer(child: Image.file(widget.f))
              : !v.value.isInitialized
                  ? const CircularProgressIndicator()
                  : GestureDetector(
                      onTap: () => setState(() {
                        if (v.value.isPlaying) {
                          v.pause();
                        } else {
                          v.play();
                        }
                      }),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)),
                        VideoProgressIndicator(v, allowScrubbing: true),
                      ]),
                    ),
        ),
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsState();
}

class _SettingsState extends State<SettingsPage> {
  final t = TextEditingController();

  void _add() {
    S.addIcon(t.text.trim());
    t.clear();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('الإعدادات')),
        body: ListenableBuilder(
          listenable: S,
          builder: (_, __) => Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: t,
                    onSubmitted: (_) => _add(),
                    decoration: const InputDecoration(hintText: 'أضف أيقونة (إيموجي)'),
                  ),
                ),
                IconButton(icon: const Icon(Icons.add_circle), onPressed: _add),
              ]),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final i in S.icons)
                  Chip(
                    label: Text(i, style: const TextStyle(fontSize: 26)),
                    onDeleted: () => S.removeIcon(i),
                  ),
              ]),
            ]),
          ),
        ),
      );
}

class StatsPage extends StatefulWidget {
  const StatsPage({super.key});
  @override
  State<StatsPage> createState() => _StatsState();
}

class _StatsState extends State<StatsPage> {
  String range = 'all';
  String metric = ''; // '' = views, otherwise an icon
  DateTimeRange? custom;
  static const names = {
    'day': 'يوم', 'week': 'أسبوع', 'month': 'شهر', 'year': 'سنة', 'all': 'الكل', 'custom': 'مخصص'
  };
  static const days = {'day': 1, 'week': 7, 'month': 30, 'year': 365};

  List<Map<String, dynamic>> get ev {
    DateTime? a, b;
    if (days.containsKey(range)) {
      a = DateTime.now().subtract(Duration(days: days[range]!));
    } else if (range == 'custom' && custom != null) {
      a = custom!.start;
      b = custom!.end.add(const Duration(days: 1));
    }
    return S.events.where((e) {
      final t = DateTime.fromMillisecondsSinceEpoch(e['t'] as int);
      return (a == null || !t.isBefore(a)) && (b == null || t.isBefore(b));
    }).toList();
  }

  Future<void> _pick() async {
    final r = await showDateRangePicker(
        context: context, firstDate: DateTime(2020), lastDate: DateTime.now());
    if (r != null) setState(() {
      custom = r;
      range = 'custom';
    });
  }

  List<MapEntry<String, int>> _rank(Iterable<String> keys) {
    final m = <String, int>{};
    for (final k in keys) {
      m[k] = (m[k] ?? 0) + 1;
    }
    return m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  Widget _thumb(String name) {
    final f = File('${vault.path}/$name');
    if (!f.existsSync()) return const Icon(Icons.broken_image);
    if (isVid(name)) return const Icon(Icons.videocam);
    return Image.file(f, width: 40, height: 40, fit: BoxFit.cover, cacheWidth: 120);
  }

  Widget _list(List<MapEntry<String, int>> r, Widget Function(String) lead) {
    if (r.isEmpty) return const Center(child: Text('لا توجد بيانات'));
    final top = r.first.value;
    return ListView.builder(
      itemCount: r.length,
      itemBuilder: (_, i) => ListTile(
        leading: SizedBox(
          width: 90,
          child: Row(children: [
            SizedBox(width: 28, child: Text('${i + 1}')),
            lead(r[i].key),
          ]),
        ),
        title: LinearProgressIndicator(value: r[i].value / top),
        trailing: Text('${r[i].value}', style: const TextStyle(fontSize: 18)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = ev;
    final iconRank = _rank(e.where((x) => x['i'] != '').map((x) => x['i'] as String));
    final mediaRank = _rank(e.where((x) => x['i'] == metric).map((x) => x['m'] as String));
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('الإحصائيات'),
          bottom: const TabBar(tabs: [Tab(text: 'الأيقونات'), Tab(text: 'الملفات')]),
        ),
        body: Column(children: [
          SizedBox(
            height: 52,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final k in names.keys)
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: ChoiceChip(
                    label: Text(names[k]!),
                    selected: range == k,
                    onSelected: (_) {
                      if (k == 'custom') {
                        _pick();
                      } else {
                        setState(() => range = k);
                      }
                    },
                  ),
                ),
            ]),
          ),
          Expanded(
            child: TabBarView(children: [
              _list(iconRank, (k) => Text(k, style: const TextStyle(fontSize: 28))),
              Column(children: [
                SizedBox(
                  height: 52,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final m in ['', ...S.icons])
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: ChoiceChip(
                          label: Text(m.isEmpty ? '👁 مشاهدات' : m),
                          selected: metric == m,
                          onSelected: (_) => setState(() => metric = m),
                        ),
                      ),
                  ]),
                ),
                Expanded(child: _list(mediaRank, _thumb)),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
