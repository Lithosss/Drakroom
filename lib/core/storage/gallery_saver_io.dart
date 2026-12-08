import 'dart:io';

import 'package:flutter/services.dart';

import 'gallery_saver_base.dart';

/// Keep in sync with `MainActivity.kt` (Android) and `AppDelegate.swift` (iOS).
const String galleryChannelName = 'iem/gallery';

GallerySaver createGallerySaver() {
  if (Platform.isAndroid || Platform.isIOS) {
    return const MethodChannelGallerySaver();
  }
  if (Platform.isMacOS) {
    return const PicturesFolderGallerySaver();
  }
  return const UnsupportedGallerySaver();
}

/// Adds the file to the system photo library through the native bridge.
class MethodChannelGallerySaver implements GallerySaver {
  const MethodChannelGallerySaver();

  static const MethodChannel _channel = MethodChannel(galleryChannelName);

  @override
  Future<SavedPhoto> saveImage({
    required String sourcePath,
    required String fileName,
    String album = 'Relay',
  }) async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'saveImage',
        <String, Object?>{
          'sourcePath': sourcePath,
          'fileName': fileName,
          'album': album,
        },
      );
      final displayPath = result?['displayPath'];
      if (displayPath is! String || displayPath.isEmpty) {
        throw const GallerySaveException('保存到系统相册失败，请重试。');
      }
      final uri = result?['uri'];
      return SavedPhoto(
        uri: uri is String ? uri : '',
        displayPath: displayPath,
      );
    } on MissingPluginException {
      throw const GallerySaveException('当前平台暂不支持保存照片。');
    } on PlatformException catch (error) {
      throw GallerySaveException(
        _messageFor(error),
        permissionDenied: error.code == 'permission_denied',
      );
    }
  }

  String _messageFor(PlatformException error) => switch (error.code) {
    'permission_denied' => '没有相册写入权限，请在系统设置中允许「Relay」访问照片。',
    'missing_file' => '照片文件已丢失，请重试。',
    'unsupported' => '当前平台暂不支持保存照片。',
    _ when error.message != null && error.message!.isNotEmpty => error.message!,
    _ => '保存到系统相册失败，请重试。',
  };
}

/// macOS has no general-purpose photo library write API for this app, so use
/// the system Pictures folder, which is what the Photos/Finder workflow uses.
class PicturesFolderGallerySaver implements GallerySaver {
  const PicturesFolderGallerySaver({String? homeDirectory})
    : _homeDirectory = homeDirectory;

  final String? _homeDirectory;

  @override
  Future<SavedPhoto> saveImage({
    required String sourcePath,
    required String fileName,
    String album = 'Relay',
  }) async {
    final home = _homeDirectory ?? Platform.environment['HOME'];
    if (home == null || home.isEmpty) {
      throw const GallerySaveException('无法找到当前用户的图片目录。');
    }
    try {
      final directory = Directory(
        '$home${Platform.pathSeparator}Pictures'
        '${Platform.pathSeparator}$album',
      );
      await directory.create(recursive: true);
      final target = await _uniqueTarget(directory, fileName);
      await File(sourcePath).copy(target.path);
      return SavedPhoto(
        uri: target.uri.toString(),
        displayPath: '图片/$album/${target.uri.pathSegments.last}',
      );
    } on FileSystemException catch (error) {
      throw GallerySaveException(
        error.message.isEmpty ? '保存到图片目录失败，请检查磁盘空间。' : error.message,
      );
    }
  }

  Future<File> _uniqueTarget(Directory directory, String fileName) async {
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final extension = dot > 0 ? fileName.substring(dot) : '';

    for (var index = 0; index < 10000; index++) {
      final name = index == 0 ? fileName : '$stem-$index$extension';
      final candidate = File('${directory.path}${Platform.pathSeparator}$name');
      if (!await candidate.exists()) return candidate;
    }
    throw const GallerySaveException('图片目录中同名文件过多，请先整理后再试。');
  }
}
