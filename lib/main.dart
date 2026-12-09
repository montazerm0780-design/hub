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

File thumbOf(String id) => File('${vault.path}/.thumbs/$id.jpg');

String fmt(int t) {
  final d = DateTime.fromMillisecondsSinceEpoch(t);
  const wd = ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
  String p(int n) => n.toString().padLeft(2, '0');
  return '${wd[d.weekday - 1]}  ${d.year}-${p(d.month)}-${p(d.day)}  ${p(d.hour)}:${p(d.minute)}';
}

Future<String?> prompt(BuildContext c, String title,
    {String initial = '', int lines = 1, String ok = 'حفظ'}) {
  final t = TextEditingController(text: initial);
  return showDialog<String>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(controller: t, autofocus: true, minLines: 1, maxLines: lines),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
        TextButton(onPressed: () => Navigator.pop(d, t.text.trim()), child: Text(ok)),
      ],
    ),
  );
}

// null = cancelled, '' = no folder, otherwise the folder name
Future<String?> pickFolder(BuildContext c) async {
  final r = await showDialog<String>(
    context: c,
    builder: (d) => SimpleDialog(title: const Text('نقل إلى'), children: [
      SimpleDialogOption(
          onPressed: () => Navigator.pop(d, ''), child: const Text('بدون مجلد (الرئيسية)')),
      for (final f in S.folders)
        SimpleDialogOption(
          onPressed: () => Navigator.pop(d, f),
          child: Row(children: [
            const Icon(Icons.folder, size: 20, color: Colors.amber),
            const SizedBox(width: 8),
            Expanded(child: Text(f)),
          ]),
        ),
      SimpleDialogOption(
          onPressed: () => Navigator.pop(d, '\u0000'), child: const Text('+ مجلد جديد')),
    ]),
  );
  if (r == '\u0000') {
    if (!c.mounted) return null;
    final n = await prompt(c, 'اسم المجلد الجديد', ok: 'إنشاء');
    if (n == null || n.isEmpty) return null;
    S.addFolder(n);
    return n;
  }
  return r;
}

class Store extends ChangeNotifier {
  List<String> labels = prefs.getStringList('labels') ?? ['عدد المشاهدة'];
  List<Map<String, dynamic>> events = (jsonDecode(prefs.getString('ev2') ?? '[]') as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  Map<String, String> names =
      Map<String, String>.from(jsonDecode(prefs.getString('names') ?? '{}') as Map);
  List<String> folders = prefs.getStringList('folders') ?? [];
  Map<String, String> folderOf =
      Map<String, String>.from(jsonDecode(prefs.getString('folderOf') ?? '{}') as Map);
  Map<String, String> notes =
      Map<String, String>.from(jsonDecode(prefs.getString('notes') ?? '{}') as Map);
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

  void _saveMeta() {
    prefs.setStringList('folders', folders);
    prefs.setString('folderOf', jsonEncode(folderOf));
    prefs.setString('notes', jsonEncode(notes));
    prefs.setString('names', jsonEncode(names));
  }

  void removeMany(Iterable<File> fs) {
    for (final f in fs) {
      final id = nameOf(f);
      try {
        f.deleteSync();
      } catch (_) {}
      final t = thumbOf(id);
      if (t.existsSync()) t.deleteSync();
      folderOf.remove(id);
      notes.remove(id);
      names.remove(id);
    }
    _saveMeta();
    load();
  }

  void remove(File f) => removeMany([f]);

  void addFolder(String n) {
    if (n.isNotEmpty && !folders.contains(n)) {
      folders.add(n);
      _saveMeta();
      notifyListeners();
    }
  }

  void renameFolder(String o, String n) {
    final i = folders.indexOf(o);
    if (n.isEmpty || n == o || i < 0 || folders.contains(n)) return;
    folders[i] = n;
    folderOf.updateAll((k, v) => v == o ? n : v);
    _saveMeta();
    notifyListeners();
  }

  void deleteFolder(String n) {
    folders.remove(n);
    folderOf.removeWhere((k, v) => v == n);
    _saveMeta();
    notifyListeners();
  }

  void move(Iterable<String> ids, String? folder) {
    for (final id in ids) {
      if (folder == null) {
        folderOf.remove(id);
      } else {
        folderOf[id] = folder;
      }
    }
    _saveMeta();
    notifyListeners();
  }

  void setNote(String id, String n) {
    if (n.isEmpty) {
      notes.remove(id);
    } else {
      notes[id] = n;
    }
    _saveMeta();
    notifyListeners();
  }

  void addMeta(List<String> ids, String? folder, String note) {
    for (final id in ids) {
      if (folder != null) folderOf[id] = folder;
      if (note.isNotEmpty) notes[id] = note;
    }
    _saveMeta();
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
  Directory('${vault.path}/.thumbs').createSync(recursive: true);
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

class Home extends StatefulWidget {
  final String? folder;
  const Home({super.key, this.folder});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  bool searching = false;
  String q = '';
  final Set<String> sel = {};

  void go(Widget p) => Navigator.push(context, MaterialPageRoute(builder: (_) => p));

  List<String> get _folders {
    if (widget.folder != null) return [];
    final qq = q.trim().toLowerCase();
    return S.folders.where((f) => qq.isEmpty || f.toLowerCase().contains(qq)).toList();
  }

  List<File> get _files {
    final qq = q.trim().toLowerCase();
    return S.files.where((f) {
      final id = nameOf(f);
      if (qq.isNotEmpty) {
        return S.disp(id).toLowerCase().contains(qq) ||
            (S.notes[id] ?? '').toLowerCase().contains(qq) ||
            (S.folderOf[id] ?? '').toLowerCase().contains(qq);
      }
      return S.folderOf[id] == widget.folder;
    }).toList();
  }

  Future<void> _newFolder() async {
    final n = await prompt(context, 'اسم المجلد الجديد', ok: 'إنشاء');
    if (n != null && n.isNotEmpty) S.addFolder(n);
  }

  Future<void> _folderMenu(String f) async {
    final a = await showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(title: Text(f), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(d, 'r'), child: const Text('تعديل الاسم')),
        SimpleDialogOption(
            onPressed: () => Navigator.pop(d, 'd'),
            child: const Text('حذف المجلد (الملفات ترجع للرئيسية)')),
      ]),
    );
    if (!mounted) return;
    if (a == 'r') {
      final n = await prompt(context, 'اسم المجلد', initial: f);
      if (n != null) S.renameFolder(f, n);
    } else if (a == 'd') {
      if (await ask(context, 'حذف المجلد "$f"؟ الملفات ما تنحذف.')) S.deleteFolder(f);
    }
  }

  Future<void> _move() async {
    final r = await pickFolder(context);
    if (r == null) return;
    S.move(sel.toList(), r.isEmpty ? null : r);
    if (mounted) setState(() => sel.clear());
  }

  Future<void> _deleteSel() async {
    if (!await ask(context, 'حذف ${sel.length} ملف نهائياً؟')) return;
    S.removeMany(S.files.where((f) => sel.contains(nameOf(f))).toList());
    if (mounted) setState(() => sel.clear());
  }

  PreferredSizeWidget _bar() {
    if (sel.isNotEmpty) {
      return AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => sel.clear())),
        title: Text('${sel.length} محدد'),
        actions: [
          IconButton(icon: const Icon(Icons.drive_file_move), onPressed: _move),
          IconButton(icon: const Icon(Icons.delete), onPressed: _deleteSel),
        ],
      );
    }
    if (searching) {
      return AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => setState(() {
            searching = false;
            q = '';
          }),
        ),
        title: TextField(
          autofocus: true,
          decoration: const InputDecoration(
              hintText: 'ابحث بالاسم أو الملاحظة أو المجلد', border: InputBorder.none),
          onChanged: (v) => setState(() => q = v),
        ),
      );
    }
    return AppBar(
      title: widget.folder == null
          ? const Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.menu_book),
              SizedBox(width: 8),
              Text('مخزن الكتب'),
            ])
          : Text(widget.folder!, overflow: TextOverflow.ellipsis),
      actions: [
        IconButton(icon: const Icon(Icons.search), onPressed: () => setState(() => searching = true)),
        if (widget.folder == null)
          IconButton(icon: const Icon(Icons.create_new_folder), onPressed: _newFolder),
        PopupMenuButton<String>(
          onSelected: (s) => go(s == 's' ? const StatsPage() : const SettingsPage()),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 's', child: Text('الإحصائيات')),
            PopupMenuItem(value: 'c', child: Text('الإعدادات')),
          ],
        ),
      ],
    );
  }

  Widget _folderTile(String f) {
    final n = S.folderOf.values.where((v) => v == f).length;
    return GestureDetector(
      onTap: () => go(Home(folder: f)),
      onLongPress: () => _folderMenu(f),
      child: Container(
        color: Colors.white10,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.folder, size: 48, color: Colors.amber),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(f, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          Text('$n', style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }

  Widget _fileTile(File f) {
    final id = nameOf(f);
    final on = sel.contains(id);
    final vid = isVid(f.path);
    final tf = thumbOf(id);
    Widget img;
    if (!vid) {
      img = Image.file(f, fit: BoxFit.cover, cacheWidth: 300);
    } else if (tf.existsSync()) {
      img = Image.file(tf, fit: BoxFit.cover, cacheWidth: 300);
    } else {
      img = Container(color: Colors.white12);
    }
    void toggle() => setState(() {
          if (on) {
            sel.remove(id);
          } else {
            sel.add(id);
          }
        });
    return GestureDetector(
      onTap: () {
        if (sel.isNotEmpty) {
          toggle();
        } else {
          go(Viewer(f));
        }
      },
      onLongPress: toggle,
      child: Stack(fit: StackFit.expand, children: [
        img,
        if (vid)
          const Center(child: Icon(Icons.play_circle_fill, size: 36, color: Colors.white70)),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            color: Colors.black54,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            child: Text(S.disp(id),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10)),
          ),
        ),
        if (on) Container(color: Colors.blue.withAlpha(120), child: const Icon(Icons.check_circle, size: 30)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: sel.isEmpty && !searching,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          setState(() {
            sel.clear();
            searching = false;
            q = '';
          });
        },
        child: Scaffold(
          appBar: _bar(),
          floatingActionButton: sel.isEmpty
              ? FloatingActionButton(
                  onPressed: () => go(Picker(folder: widget.folder)), child: const Icon(Icons.add))
              : null,
          body: ListenableBuilder(
            listenable: S,
            builder: (_, __) {
              final fo = _folders;
              final fi = _files;
              if (fo.isEmpty && fi.isEmpty) {
                return Center(child: Text(q.isNotEmpty ? 'لا توجد نتائج' : 'فارغ، اضغط + للإضافة من المعرض'));
              }
              return GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
                itemCount: fo.length + fi.length,
                itemBuilder: (_, i) =>
                    i < fo.length ? _folderTile(fo[i]) : _fileTile(fi[i - fo.length]),
              );
            },
          ),
        ),
      );
}

// Pick photos/videos from the phone gallery, move them into the vault.
class Picker extends StatefulWidget {
  final String? folder;
  const Picker({super.key, this.folder});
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

  Future<void> _start() async {
    final note = await prompt(context, 'ملاحظة لكل الملفات المحددة (اختياري)',
        lines: 3, ok: 'نقل للخزنة');
    if (note == null) return;
    await _import(note);
  }

  Future<void> _import(String note) async {
    setState(() {
      busy = true;
      done = 0;
    });
    final ids = <String>[]; // gallery ids (to delete originals)
    final newIds = <String>[]; // vault file names
    for (final a in sel) {
      try {
        final f = (await a.originFile) ?? (await a.file);
        if (f != null) {
          final t = a.title ?? '${a.id}.${a.type == AssetType.video ? 'mp4' : 'jpg'}';
          final vid = '${DateTime.now().microsecondsSinceEpoch}_$t';
          await f.copy('${vault.path}/$vid');
          if (a.type == AssetType.video) {
            try {
              final b = await a.thumbnailDataWithSize(const ThumbnailSize.square(400));
              if (b != null) await thumbOf(vid).writeAsBytes(b);
            } catch (_) {}
          }
          ids.add(a.id);
          newIds.add(vid);
        }
      } catch (_) {}
      if (mounted) setState(() => done++);
    }
    S.addMeta(newIds, widget.folder, note);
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
      appBar: AppBar(
        title: Text(widget.folder == null ? 'المعرض (${sel.length})' : 'إلى ${widget.folder} (${sel.length})'),
        actions: [
          if (sel.isNotEmpty && !busy) TextButton(onPressed: _start, child: const Text('نقل للخزنة')),
        ],
      ),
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
    final v = await prompt(context, 'تعديل الاسم', initial: S.disp(id));
    if (v != null && v.isNotEmpty) {
      S.rename(id, v);
      if (mounted) setState(() {});
    }
  }

  Future<void> _note() async {
    final v = await prompt(context, 'ملاحظة', initial: S.notes[id] ?? '', lines: 4);
    if (v != null) {
      S.setNote(id, v);
      if (mounted) setState(() {});
    }
  }

  Future<void> _moveTo() async {
    final r = await pickFolder(context);
    if (r == null) return;
    S.move([id], r.isEmpty ? null : r);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم النقل')));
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
    final note = S.notes[id] ?? '';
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
                      if (s == 'n') _note();
                      if (s == 'm') _moveTo();
                      if (s == 'r') _rename();
                      if (s == 'b') _restore();
                      if (s == 'd') _delete();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'n', child: Text('ملاحظة')),
                      PopupMenuItem(value: 'm', child: Text('نقل إلى مجلد')),
                      PopupMenuItem(value: 'r', child: Text('تعديل الاسم')),
                      PopupMenuItem(value: 'b', child: Text('استرجاع للمعرض')),
                      PopupMenuItem(value: 'd', child: Text('حذف')),
                    ],
                  ),
                ],
              ),
        body: Column(children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              Center(child: content),
              if (full)
                Positioned(
                  top: 8,
                  left: 8,
                  child: IconButton(
                      icon: const Icon(Icons.fullscreen_exit), onPressed: _toggleFull),
                ),
            ]),
          ),
          if (!full && note.isNotEmpty)
            Container(
              width: double.infinity,
              color: Colors.white10,
              padding: const EdgeInsets.all(12),
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: SingleChildScrollView(child: Text(note)),
                ),
              ),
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

  // every single record: day + hour
  void _detail(String title, List<Map<String, dynamic>> es,
      String Function(Map<String, dynamic>) sub) {
    final l = [...es]..sort((a, b) => (b['t'] as int).compareTo(a['t'] as int));
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('$title  (${l.length})', style: const TextStyle(fontSize: 18)),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: l.length,
              itemBuilder: (_, i) => ListTile(
                dense: true,
                title: Text(fmt(l[i]['t'] as int)),
                subtitle: Text(sub(l[i])),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _thumb(String id) {
    final f = File('${vault.path}/$id');
    if (!f.existsSync()) return const SizedBox(width: 40, child: Icon(Icons.broken_image));
    if (isVid(id)) {
      final t = thumbOf(id);
      if (t.existsSync()) {
        return Image.file(t, width: 40, height: 40, fit: BoxFit.cover, cacheWidth: 120);
      }
      return const SizedBox(width: 40, child: Icon(Icons.videocam));
    }
    return Image.file(f, width: 40, height: 40, fit: BoxFit.cover, cacheWidth: 120);
  }

  Widget _list(List<(String, int, int)> r, String Function(String) title,
      void Function(String) onTap,
      [Widget Function(String)? lead]) {
    if (r.isEmpty) return const Center(child: Text('لا توجد بيانات'));
    final top = r.first.$2;
    return ListView.builder(
      itemCount: r.length,
      itemBuilder: (_, i) {
        final (k, n, last) = r[i];
        return ListTile(
          onTap: () => onTap(k),
          leading: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('${i + 1}'),
            if (lead != null) ...[const SizedBox(width: 8), lead(k)],
          ]),
          title: Text(title(k), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 4),
            LinearProgressIndicator(value: n / top),
            const SizedBox(height: 4),
            Text('آخر مرة: ${fmt(last)}', style: const TextStyle(fontSize: 12)),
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
    final fe = e.where((x) => metric.isEmpty || x['l'] == metric).toList();
    final mediaRank = _rank(fe, (x) => x['m'] as String);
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
              _list(
                labelRank,
                (k) => k,
                (k) => _detail(k, e.where((x) => x['l'] == k).toList(),
                    (x) => S.disp(x['m'] as String)),
              ),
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
                Expanded(
                  child: _list(
                    mediaRank,
                    S.disp,
                    (k) => _detail(S.disp(k), fe.where((x) => x['m'] == k).toList(),
                        (x) => x['l'] as String),
                    _thumb,
                  ),
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
