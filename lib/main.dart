import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

late SharedPreferences prefs;
late Directory vault;
final S = Store(); // lazy: created after prefs is ready

bool isVid(String p) =>
    RegExp(r'\.(mp4|mov|mkv|avi|webm|3gp|m4v)$', caseSensitive: false).hasMatch(p);
String nameOf(File f) => f.path.split('/').last;

Future<bool> ask(BuildContext c, String msg) async =>
    await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(content: Text(msg), actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لا')),
        TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('نعم')),
      ]),
    ) ??
    false;

class Store extends ChangeNotifier {
  List<String> labels = prefs.getStringList('labels') ?? ['عدد المشاهدة'];
  List<Map<String, dynamic>> events = (jsonDecode(prefs.getString('ev2') ?? '[]') as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  Map<String, String> names =
      Map<String, String>.from(jsonDecode(prefs.getString('names') ?? '{}') as Map);
  List<File> files = [];
  bool locked = true;
  bool skipLock = false; // true while system dialogs are open

  String? get pin => prefs.getString('pin');
  String _hash(String p) => sha256.convert(utf8.encode('hub:$p')).toString();
  bool check(String p) => pin == _hash(p);
  void setPin(String p) => prefs.setString('pin', _hash(p));
  void unlock() {
    locked = false;
    notifyListeners();
  }

  void lock() {
    if (pin != null && !locked) {
      locked = true;
      notifyListeners();
    }
  }

  void load() {
    files = vault.listSync().whereType<File>().toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    notifyListeners();
  }

  void remove(File f) {
    f.deleteSync();
    load();
  }

  String disp(String id) => names[id] ?? id.replaceFirst(RegExp(r'^\d+_'), '');

  String fileTitle(String id) {
    var t = disp(id).replaceAll('/', '-');
    final ext = id.contains('.') ? id.split('.').last : (isVid(id) ? 'mp4' : 'jpg');
    if (!t.toLowerCase().endsWith('.${ext.toLowerCase()}')) t = '$t.$ext';
    return t;
  }

  void rename(String id, String n) {
    names[id] = n.replaceAll('/', '-');
    prefs.setString('names', jsonEncode(names));
    notifyListeners();
  }

  void _persist() {
    prefs.setStringList('labels', labels);
    prefs.setString('ev2', jsonEncode(events));
  }

  void addLabel(String s) {
    if (s.isNotEmpty && !labels.contains(s)) {
      labels.add(s);
      _persist();
      notifyListeners();
    }
  }

  void removeLabel(String s) {
    labels.remove(s);
    _persist();
    notifyListeners();
  }

  void log(String media, String label) {
    events.add({'m': media, 'l': label, 't': DateTime.now().millisecondsSinceEpoch});
    _persist();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  vault = Directory('${(await getApplicationDocumentsDirectory()).path}/vault')
    ..createSync(recursive: true);
  S.load();
  runApp(const App());
}

class App extends StatefulWidget {
  const App({super.key});
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused && !S.skipLock) S.lock();
  }

  @override
  Future<bool> didPopRoute() async => S.locked; // back button does nothing while locked

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF8D5524), brightness: Brightness.dark),
        ),
        home: const Home(),
        builder: (c, w) => Directionality(
          textDirection: TextDirection.rtl,
          child: ListenableBuilder(
            listenable: S,
            builder: (_, __) => Stack(
              fit: StackFit.expand,
              children: [w!, if (S.locked) const LockScreen()],
            ),
          ),
        ),
      );
}

class LockScreen extends StatefulWidget {
  const LockScreen({super.key});
  @override
  State<LockScreen> createState() => _LockState();
}

class _LockState extends State<LockScreen> {
  String e = '';
  String? first;
  String msg = '';
  bool get setup => S.pin == null;

  void _tap(String d) {
    if (e.length < 8) {
      setState(() {
        e += d;
        msg = '';
      });
    }
  }

  void _back() {
    if (e.isNotEmpty) setState(() => e = e.substring(0, e.length - 1));
  }

  void _ok() {
    if (e.length < 4) {
      setState(() => msg = 'الرمز 4 أرقام على الأقل');
      return;
    }
    if (setup) {
      if (first == null) {
        setState(() {
          first = e;
          e = '';
          msg = '';
        });
      } else if (first == e) {
        S.setPin(e);
        S.unlock();
      } else {
        setState(() {
          first = null;
          e = '';
          msg = 'الرمزان مختلفان، ابدأ من جديد';
        });
      }
    } else if (S.check(e)) {
      S.unlock();
    } else {
      setState(() {
        e = '';
        msg = 'رمز خاطئ';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = !setup
        ? 'أدخل الرمز السري'
        : (first == null ? 'اختر رمزاً سرياً (4 أرقام أو أكثر)' : 'أعد إدخال الرمز');
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.menu_book, size: 56),
              const SizedBox(height: 8),
              const Text('مخزن الكتب',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              Text(title, style: const TextStyle(fontSize: 18)),
              SizedBox(
                height: 56,
                child: Center(
                  child: Text('●' * e.length,
                      style: const TextStyle(fontSize: 26, letterSpacing: 6)),
                ),
              ),
              Text(msg, style: const TextStyle(color: Colors.redAccent)),
              const SizedBox(height: 12),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Column(children: [
                  for (final row in const [
                    ['1', '2', '3'],
                    ['4', '5', '6'],
                    ['7', '8', '9'],
                    ['⌫', '0', '✓'],
                  ])
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      for (final k in row)
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: SizedBox(
                            width: 72,
                            height: 72,
                            child: FilledButton.tonal(
                              onPressed: () {
                                if (k == '⌫') {
                                  _back();
                                } else if (k == '✓') {
                                  _ok();
                                } else {
                                  _tap(k);
                                }
                              },
                              child: Text(k, style: const TextStyle(fontSize: 24)),
                            ),
                          ),
                        ),
                    ]),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class Home extends StatelessWidget {
  const Home({super.key});

  @override
  Widget build(BuildContext context) {
    void go(Widget p) => Navigator.push(context, MaterialPageRoute(builder: (_) => p));
    return Scaffold(
      appBar: AppBar(
          title: const Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.menu_book),
            SizedBox(width: 8),
            Text('مخزن الكتب'),
          ]),
          actions: [
        IconButton(icon: const Icon(Icons.bar_chart), onPressed: () => go(const StatsPage())),
        IconButton(icon: const Icon(Icons.settings), onPressed: () => go(const SettingsPage())),
      ]),
      floatingActionButton: FloatingActionButton(
          onPressed: () => go(const Picker()), child: const Icon(Icons.add)),
      body: ListenableBuilder(
        listenable: S,
        builder: (_, __) => S.files.isEmpty
            ? const Center(child: Text('اضغط + لإضافة صور وفديوات من المعرض'))
            : GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
                itemCount: S.files.length,
                itemBuilder: (_, i) {
                  final f = S.files[i];
                  return GestureDetector(
                    onTap: () => go(Viewer(f)),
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

// Pick photos/videos from the phone gallery, move them into the vault.
class Picker extends StatefulWidget {
  const Picker({super.key});
  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> {
  List<AssetEntity> items = [];
  final List<AssetEntity> sel = [];
  bool loading = true, busy = false;
  String? err;
  int done = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    S.skipLock = true;
    final ps = await PhotoManager.requestPermissionExtend().whenComplete(() => S.skipLock = false);
    if (!ps.hasAccess) {
      if (mounted) {
        setState(() {
          loading = false;
          err = 'اسمح للتطبيق بالوصول للصور والفديوات من إعدادات الجوال';
        });
      }
      return;
    }
    final paths = await PhotoManager.getAssetPathList(type: RequestType.common, onlyAll: true);
    final list = paths.isEmpty
        ? <AssetEntity>[]
        : await paths.first.getAssetListPaged(page: 0, size: 3000);
    if (mounted) {
      setState(() {
        items = list;
        loading = false;
      });
    }
  }

  Future<void> _import() async {
    setState(() {
      busy = true;
      done = 0;
    });
    final ids = <String>[];
    for (final a in sel) {
      try {
        final f = (await a.originFile) ?? (await a.file);
        if (f != null) {
          final t = a.title ?? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}';
          await f.copy('${vault.path}/${DateTime.now().microsecondsSinceEpoch}_$t');
          ids.add(a.id);
        }
      } catch (_) {}
      if (mounted) setState(() => done++);
    }
    if (ids.isNotEmpty) {
      // remove originals from the gallery (Android asks for confirmation)
      S.skipLock = true;
      try {
        await PhotoManager.editor.deleteWithIds(ids);
      } catch (_) {
      } finally {
        S.skipLock = false;
      }
    }
    S.load();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (busy) {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text('جاري النقل $done / ${sel.length}'),
        ]),
      );
    } else if (loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (err != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(err!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(
                onPressed: () => PhotoManager.openSetting(), child: const Text('فتح الإعدادات')),
          ]),
        ),
      );
    } else {
      body = GridView.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4, mainAxisSpacing: 2, crossAxisSpacing: 2),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final a = items[i];
          final on = sel.contains(a);
          return GestureDetector(
            onTap: () => setState(() {
              if (on) {
                sel.remove(a);
              } else {
                sel.add(a);
              }
            }),
            child: Stack(fit: StackFit.expand, children: [
              Thumb(a, key: ValueKey(a.id)),
              if (a.type == AssetType.video)
                const Positioned(bottom: 2, left: 2, child: Icon(Icons.videocam, size: 18)),
              if (on)
                Container(
                    color: Colors.blue.withAlpha(120),
                    child: const Icon(Icons.check_circle, size: 30)),
            ]),
          );
        },
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text('المعرض (${sel.length})'), actions: [
        if (sel.isNotEmpty && !busy)
          TextButton(onPressed: _import, child: const Text('نقل للخزنة')),
      ]),
      body: body,
    );
  }
}

class Thumb extends StatefulWidget {
  final AssetEntity a;
  const Thumb(this.a, {super.key});
  @override
  State<Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<Thumb> {
  late final Future<Uint8List?> f =
      widget.a.thumbnailDataWithSize(const ThumbnailSize.square(200));
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: f,
        builder: (_, s) => s.data == null
            ? Container(color: Colors.white10)
            : Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true),
      );
}

class Viewer extends StatefulWidget {
  final File f;
  const Viewer(this.f, {super.key});
  @override
  State<Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<Viewer> with WidgetsBindingObserver {
  VideoPlayerController? c;
  bool full = false;
  late final String id = nameOf(widget.f);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (isVid(widget.f.path)) {
      c = VideoPlayerController.file(widget.f)
        ..initialize().then((_) {
          if (mounted) {
            setState(() {});
            c!.play();
          }
        }).catchError((_) {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) c?.pause();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    c?.dispose();
    super.dispose();
  }

  void _toggle() {
    final v = c;
    if (v == null) return;
    if (v.value.isPlaying) {
      v.pause();
    } else {
      v.play();
    }
  }

  void _toggleFull() {
    setState(() => full = !full);
    SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    final v = c;
    if (full && v != null && v.value.isInitialized && v.value.aspectRatio > 1) {
      SystemChrome.setPreferredOrientations(
          [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
  }

  Future<void> _exit() async {
    c?.pause();
    if (S.labels.isNotEmpty) {
      final hits = <String, int>{};
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, set) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  const Text('سجّل', style: TextStyle(fontSize: 18)),
                  const Spacer(),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ]),
                Flexible(
                  child: SingleChildScrollView(
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final l in S.labels)
                        ActionChip(
                          label: Text(hits[l] == null ? l : '$l  ×${hits[l]}'),
                          onPressed: () async {
                            if (await ask(ctx, 'متأكد؟  ($l)')) {
                              S.log(id, l);
                              set(() => hits[l] = (hits[l] ?? 0) + 1);
                            }
                          },
                        ),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _rename() async {
    final t = TextEditingController(text: S.disp(id));
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('تعديل الاسم'),
        content: TextField(controller: t, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(d, t.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    if (v != null && v.isNotEmpty) {
      S.rename(id, v);
      if (mounted) setState(() {});
    }
  }

  Future<void> _delete() async {
    if (!await ask(context, 'حذف نهائي من التطبيق؟')) return;
    c?.pause();
    S.remove(widget.f);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _restore() async {
    if (!await ask(context, 'إرجاع الملف إلى المعرض وحذفه من الخزنة؟')) return;
    S.skipLock = true;
    try {
      final ps = await PhotoManager.requestPermissionExtend();
      if (!ps.hasAccess) throw 'no access';
      final title = S.fileTitle(id);
      if (isVid(widget.f.path)) {
        await PhotoManager.editor.saveVideo(widget.f, title: title);
      } else {
        await PhotoManager.editor.saveImageWithPath(widget.f.path, title: title);
      }
    } catch (_) {
      S.skipLock = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('فشل الإرجاع، تأكد من صلاحية المعرض')));
      }
      return;
    }
    S.skipLock = false;
    c?.pause();
    S.remove(widget.f);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final v = c;
    Widget content;
    if (v == null) {
      content = InteractiveViewer(child: Image.file(widget.f));
    } else if (!v.value.isInitialized) {
      content = const CircularProgressIndicator();
    } else {
      content = Column(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: GestureDetector(
            onTap: _toggle,
            child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)),
          ),
        ),
        VideoProgressIndicator(v,
            allowScrubbing: true, padding: const EdgeInsets.symmetric(vertical: 8)),
        ValueListenableBuilder<VideoPlayerValue>(
          valueListenable: v,
          builder: (_, val, __) => IconButton(
            iconSize: 44,
            icon: Icon(val.isPlaying ? Icons.pause_circle : Icons.play_circle),
            onPressed: _toggle,
          ),
        ),
      ]);
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (full) {
          _toggleFull();
        } else {
          _exit();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: full
            ? null
            : AppBar(
                backgroundColor: Colors.black,
                leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: _exit),
                title: Text(S.disp(id),
                    style: const TextStyle(fontSize: 16), overflow: TextOverflow.ellipsis),
                actions: [
                  IconButton(icon: const Icon(Icons.fullscreen), onPressed: _toggleFull),
                  PopupMenuButton<String>(
                    onSelected: (s) {
                      if (s == 'r') _rename();
                      if (s == 'b') _restore();
                      if (s == 'd') _delete();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'r', child: Text('تعديل الاسم')),
                      PopupMenuItem(value: 'b', child: Text('استرجاع للمعرض')),
                      PopupMenuItem(value: 'd', child: Text('حذف')),
                    ],
                  ),
                ],
              ),
        body: Stack(fit: StackFit.expand, children: [
          Center(child: content),
          if (full)
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(icon: const Icon(Icons.fullscreen_exit), onPressed: _toggleFull),
            ),
        ]),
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
    S.addLabel(t.text.trim());
    t.clear();
  }

  Future<void> _changePin() async {
    final a = TextEditingController(), b = TextEditingController();
    String? err;
    await showDialog(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, set) => AlertDialog(
          title: const Text('تغيير الرمز السري'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: a,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'الرمز الحالي')),
            TextField(
                controller: b,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'الرمز الجديد (4 أرقام أو أكثر)')),
            if (err != null) Text(err!, style: const TextStyle(color: Colors.redAccent)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
            TextButton(
              onPressed: () {
                if (!S.check(a.text)) {
                  set(() => err = 'الرمز الحالي غير صحيح');
                } else if (b.text.length < 4) {
                  set(() => err = 'الرمز الجديد قصير');
                } else {
                  S.setPin(b.text);
                  Navigator.pop(d);
                }
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('الإعدادات')),
        body: ListenableBuilder(
          listenable: S,
          builder: (_, __) => ListView(padding: const EdgeInsets.all(16), children: [
            const Text('الخيارات اللي تظهر لك بعد الخروج من الفديو أو الصورة'),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: t,
                  onSubmitted: (_) => _add(),
                  decoration: const InputDecoration(hintText: 'اكتب خياراً جديداً'),
                ),
              ),
              IconButton(icon: const Icon(Icons.add_circle), onPressed: _add),
            ]),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final l in S.labels) Chip(label: Text(l), onDeleted: () => S.removeLabel(l)),
            ]),
            const Divider(height: 32),
            ListTile(
              leading: const Icon(Icons.lock),
              title: const Text('تغيير الرمز السري'),
              onTap: _changePin,
            ),
          ]),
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
  String metric = ''; // '' = all labels
  DateTimeRange? custom;
  static const names = {
    'day': 'يوم',
    'week': 'أسبوع',
    'month': 'شهر',
    'year': 'سنة',
    'all': 'الكل',
    'custom': 'مخصص'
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
    if (r != null) {
      setState(() {
        custom = r;
        range = 'custom';
      });
    }
  }

  List<(String, int, int)> _rank(
      Iterable<Map<String, dynamic>> es, String Function(Map<String, dynamic>) key) {
    final n = <String, int>{};
    final last = <String, int>{};
    for (final e in es) {
      final k = key(e);
      n[k] = (n[k] ?? 0) + 1;
      final t = e['t'] as int;
      if (t > (last[k] ?? 0)) last[k] = t;
    }
    return n.keys.map((k) => (k, n[k]!, last[k]!)).toList()
      ..sort((a, b) => b.$2.compareTo(a.$2));
  }

  String _d(int t) => DateTime.fromMillisecondsSinceEpoch(t).toString().substring(0, 16);

  Widget _thumb(String id) {
    final f = File('${vault.path}/$id');
    if (!f.existsSync()) return const SizedBox(width: 40, child: Icon(Icons.broken_image));
    if (isVid(id)) return const SizedBox(width: 40, child: Icon(Icons.videocam));
    return Image.file(f, width: 40, height: 40, fit: BoxFit.cover, cacheWidth: 120);
  }

  Widget _list(List<(String, int, int)> r, String Function(String) title,
      [Widget Function(String)? lead]) {
    if (r.isEmpty) return const Center(child: Text('لا توجد بيانات'));
    final top = r.first.$2;
    return ListView.builder(
      itemCount: r.length,
      itemBuilder: (_, i) {
        final (k, n, last) = r[i];
        return ListTile(
          leading: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('${i + 1}'),
            if (lead != null) ...[const SizedBox(width: 8), lead(k)],
          ]),
          title: Text(title(k), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 4),
            LinearProgressIndicator(value: n / top),
            const SizedBox(height: 4),
            Text('آخر مرة: ${_d(last)}', style: const TextStyle(fontSize: 12)),
          ]),
          trailing: Text('$n', style: const TextStyle(fontSize: 20)),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = ev;
    final labelRank = _rank(e, (x) => x['l'] as String);
    final mediaRank = _rank(
        e.where((x) => metric.isEmpty || x['l'] == metric), (x) => x['m'] as String);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('الإحصائيات'),
          bottom: const TabBar(tabs: [Tab(text: 'الخيارات'), Tab(text: 'الملفات')]),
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
              _list(labelRank, (k) => k),
              Column(children: [
                SizedBox(
                  height: 52,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final m in ['', ...S.labels])
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: ChoiceChip(
                          label: Text(m.isEmpty ? 'الكل' : m),
                          selected: metric == m,
                          onSelected: (_) => setState(() => metric = m),
                        ),
                      ),
                  ]),
                ),
                Expanded(child: _list(mediaRank, S.disp, _thumb)),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
