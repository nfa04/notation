import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:path/path.dart' as p;

/// Where the accelerator's plans of a model are kept, and which of them are known to be good. MIGraphX makes a plan for each input size
/// (minutes the first time) and keeps it in a folder; ONNX Runtime 1.23 names a plan by a hash of the shapes and, for the first run of a
/// session, loads the plan called "-0" WITHOUT checking its size. So every size gets a folder of its own, holding that one plan:
///
///     <the plugin's migraphx folder>/plans/<model file>-<bytes>-<mtime ms>/<size>/
///
/// A size is READY when its folder has a file called [readyMark]; the app writes it only after a run that really took place on the
/// accelerator and had the right shape. A folder with plan files but no mark was left half way (a crash while the plan was written) and is
/// emptied before a plan is made there again. A new download of the model file is a new model folder (the old one is deleted).
///
/// (The older flat plan files and notation-plans.json of earlier versions are ignored here.)
class AcceleratorPlans {
  /// The file that says a size's plan is complete and was checked.
  static const readyMark = 'ready';

  /// The folder of the plans (as the plugin works it out on Linux), or null where there is none. Tests set [folderForTests].
  static Directory? get folder {
    if (folderForTests != null) return folderForTests;
    if (kIsWeb || !Platform.isLinux) return null;
    final xdg = Platform.environment['XDG_CACHE_HOME'], home = Platform.environment['HOME'];
    final base = xdg != null && xdg.isNotEmpty ? xdg : (home == null ? null : '$home/.cache');
    return base == null ? null : Directory('$base/flutter_onnxruntime/migraphx');
  }

  @visibleForTesting
  static Directory? folderForTests;

  /// The name of the model's folder: file name, length and time (a new download is a new model, whose plans are made again).
  static Future<String?> _modelOf(String modelPath) async {
    final f = File(modelPath);
    if (!await f.exists()) return null;
    final stat = await f.stat();
    return '${p.basename(modelPath)}-${stat.size}-${stat.modified.millisecondsSinceEpoch}';
  }

  /// The folder name of an input size: names like "10x64" stay as they are, a model of one size (key '') is "one".
  static String sizeName(String size) {
    final safe = size.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    return safe.isEmpty || safe == '.' || safe == '..' ? 'one' : safe;
  }

  /// The folder for the plan of [size] of the model at [modelPath] (made when [create]); null when there is none (no model, or no place
  /// for plans on this platform).
  static Future<Directory?> sizeFolder(String modelPath, String size, {bool create = false}) async {
    final root = folder, model = await _modelOf(modelPath);
    if (root == null || model == null) return null;
    final dir = Directory(p.join(root.path, 'plans', model, sizeName(size)));
    if (create) await dir.create(recursive: true);
    return dir;
  }

  /// The names of the non-empty plan files (*.mxr) in [dir].
  static Future<Set<String>> _plansIn(Directory dir) async {
    final out = <String>{};
    try {
      if (!await dir.exists()) return out;
      await for (final e in dir.list(followLinks: false)) {
        if (e is File && e.path.endsWith('.mxr') && await e.length() > 0) out.add(p.basename(e.path));
      }
    } catch (e) {
      debugPrint('onnx: could not list the plan files ($e)');
    }
    return out;
  }

  /// The plan files of [size] now (names), for finding out whether loading made a new one.
  static Future<Set<String>> planFiles(String modelPath, String size) async {
    final dir = await sizeFolder(modelPath, size);
    return dir == null ? {} : _plansIn(dir);
  }

  /// Whether the plan of [size] is complete and checked: the mark, and a plan file beside it.
  static Future<bool> isReady(String modelPath, String size) async {
    final dir = await sizeFolder(modelPath, size);
    return dir != null && await File(p.join(dir.path, readyMark)).exists() && (await _plansIn(dir)).isNotEmpty;
  }

  /// The sizes (folder names) of the model at [modelPath] whose plan is ready.
  static Future<Set<String>> sizes(String modelPath) async {
    final root = folder, model = await _modelOf(modelPath);
    if (root == null || model == null) return {};
    final dir = Directory(p.join(root.path, 'plans', model));
    if (!await dir.exists()) return {};
    final out = <String>{};
    try {
      await for (final e in dir.list(followLinks: false)) {
        if (e is Directory && await File(p.join(e.path, readyMark)).exists() && (await _plansIn(e)).isNotEmpty) out.add(p.basename(e.path));
      }
    } catch (e) {
      debugPrint('onnx: could not list the plans ($e)');
    }
    return out;
  }

  /// Notes that the plan of [size] is complete and was checked (after a run on the accelerator that had the right shape). Only when
  /// the folder holds a plan file: false (nothing written) when it does not, or the mark could not be written.
  static Future<bool> markReady(String modelPath, String size) async {
    try {
      final dir = await sizeFolder(modelPath, size, create: true);
      if (dir == null) return false;
      if ((await _plansIn(dir)).isEmpty) {
        debugPrint('onnx: the folder of size "$size" has no plan file, not marked ready');
        return false;
      }
      // (written under another name and renamed: a mark is there whole or not at all)
      final tmp = File(p.join(dir.path, '$readyMark.tmp'));
      await tmp.writeAsString(DateTime.now().toIso8601String(), flush: true);
      await tmp.rename(p.join(dir.path, readyMark));
      await _dropOldDownloads(modelPath);
      return true;
    } catch (e) {
      debugPrint('onnx: could not note the plan of size "$size" ($e)');
      return false;
    }
  }

  /// Empties the folder of [size]: a plan that was left half way, or that gave a wrong answer. The size is not ready afterwards.
  static Future<void> reset(String modelPath, String size) async {
    try {
      final dir = await sizeFolder(modelPath, size);
      if (dir == null || !await dir.exists()) return;
      await for (final e in dir.list(followLinks: false)) {
        // (the mark first: should this stop half way, the size is not taken for ready)
        if (p.basename(e.path) == readyMark) await e.delete(recursive: true);
      }
      await for (final e in dir.list(followLinks: false)) {
        await e.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('onnx: could not empty the plan folder of size "$size" ($e)');
    }
  }

  /// Deletes the folders of older downloads of the same file.
  static Future<void> _dropOldDownloads(String modelPath) async {
    final root = folder, model = await _modelOf(modelPath);
    if (root == null || model == null) return;
    final plans = Directory(p.join(root.path, 'plans'));
    final name = RegExp.escape(p.basename(modelPath));
    final old = RegExp('^$name-\\d+-\\d+\$');
    if (!await plans.exists()) return;
    await for (final e in plans.list(followLinks: false)) {
      final base = p.basename(e.path);
      if (base != model && old.hasMatch(base)) await e.delete(recursive: true);
    }
  }
}
