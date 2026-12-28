import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../../backend/service/portal/portal_catalog_service.dart';
import '../../backend/service/portal/portal_models.dart';
import '../../backend/service/qrcode/qr_image_picker.dart';
import '../../backend/storage/cache_storage.dart';
import 'portal_icon_view.dart';

Uint8List _thumbnail(Uint8List source) {
  final image = img.decodeImage(source, frame: 0);
  if (image == null) throw const FormatException();
  final square = img.copyResizeCropSquare(
    img.bakeOrientation(image),
    size: 192,
  );
  return img.encodePng(
    img.Image.fromBytes(
      width: 192,
      height: 192,
      bytes: square.getBytes(order: img.ChannelOrder.rgba).buffer,
      numChannels: 4,
    ),
  );
}

class PortalShortcut {
  const PortalShortcut({this.label = '', this.icon});
  final String label;
  final Uint8List? icon;

  static File _file(String account) => File(
    CacheStorage.getDataFilePath(
      'portal_shortcuts_${PortalCatalogService.accountKey(account)}.json',
    ),
  );

  static Future<Map<String, PortalShortcut>> load(String account) async {
    if (account.isEmpty) return {};
    final file = _file(account);
    if (!await file.exists()) return {};
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return data.map(
      (key, value) => MapEntry(
        key,
        PortalShortcut(
          label: value['label'] as String,
          icon: value['icon'] == null
              ? null
              : base64Decode(value['icon'] as String),
        ),
      ),
    );
  }

  Future<Map<String, PortalShortcut>> save(String account, String key) async {
    if (account.isEmpty) throw StateError('missing account');
    final values = await load(account);
    if (label.isEmpty && icon == null) {
      values.remove(key);
    } else {
      values[key] = this;
    }
    final file = _file(account);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode(
        values.map(
          (k, v) => MapEntry(k, {
            'label': v.label,
            'icon': v.icon == null ? null : base64Encode(v.icon!),
          }),
        ),
      ),
      flush: true,
    );
    await temp.rename(file.path);
    return values;
  }

  Widget render(PortalEntry entry, double size) {
    final original = PortalIconView(entry: entry, size: size);
    if (icon == null) return original;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .25),
      child: Image.memory(
        icon!,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => original,
      ),
    );
  }
}

class ShortcutEditor extends StatefulWidget {
  const ShortcutEditor({super.key, required this.entry, required this.initial});
  final PortalEntry entry;
  final PortalShortcut initial;
  @override
  State<ShortcutEditor> createState() => _ShortcutEditorState();
}

class _ShortcutEditorState extends State<ShortcutEditor> {
  late final _text = TextEditingController(
    text: widget.initial.label.isEmpty
        ? widget.entry.name
        : widget.initial.label,
  );
  late Uint8List? _icon = widget.initial.icon;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await QrPlatformInput().pickFromGallery();
      if (result == null || !mounted) return;
      final bytes = await compute(_thumbnail, result.bytes);
      if (mounted) setState(() => _icon = bytes);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取图片，请重新选择');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('编辑快捷服务'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PortalShortcut(icon: _icon).render(widget.entry, 64),
        TextButton(
          onPressed: _busy ? null : _pick,
          child: Text(_busy ? '正在处理图片' : '从图库选择图标'),
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        TextField(
          controller: _text,
          decoration: InputDecoration(
            labelText: '文字说明',
            hintText: widget.entry.name,
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _busy
            ? null
            : () => setState(() {
                _icon = null;
                _text.text = widget.entry.name;
                _error = null;
              }),
        child: const Text('恢复默认'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _busy
            ? null
            : () {
                final label = _text.text.trim();
                Navigator.pop(
                  context,
                  PortalShortcut(
                    label: label == widget.entry.name ? '' : label,
                    icon: _icon,
                  ),
                );
              },
        child: const Text('保存'),
      ),
    ],
  );
}
