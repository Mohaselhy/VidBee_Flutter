// 通知服务
// 用于显示下载进度的通知显示

import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../../shared/i18n/app_localizations.dart';

/// 通知服务类
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  AppLocalizations messages = AppLocalizations(const Locale('en'));

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _isInitialized = false;
  Future<void>? _initializationFuture;
  final _pendingTaps = <String>[];
  final _tapEvents = StreamController<void>.broadcast();

  Stream<void> get tapEvents => _tapEvents.stream;

  List<String> takePendingTaps() {
    final taps = List<String>.of(_pendingTaps);
    _pendingTaps.clear();
    return taps;
  }

  void _receiveTap(NotificationResponse response) {
    acceptTapPayload(response.payload);
  }

  @visibleForTesting
  void acceptTapPayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    _pendingTaps.add(payload);
    _tapEvents.add(null);
  }

  /// 初始化通知服务
  Future<void> initialize() {
    if (_isInitialized) return Future<void>.value();
    final currentInitialization = _initializationFuture;
    if (currentInitialization != null) return currentInitialization;

    final initialization = _initialize();
    _initializationFuture = initialization;
    return initialization.whenComplete(() {
      if (identical(_initializationFuture, initialization)) {
        _initializationFuture = null;
      }
    });
  }

  Future<void> _initialize() async {
    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const DarwinInitializationSettings iosSettings =
        DarwinInitializationSettings();
    const InitializationSettings settings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _notifications.initialize(
      settings,
      onDidReceiveNotificationResponse: _receiveTap,
    );
    final launch = await _notifications.getNotificationAppLaunchDetails();
    final response = launch?.notificationResponse;
    if (launch?.didNotificationLaunchApp == true && response != null) {
      _receiveTap(response);
    }
    _isInitialized = true;
  }

  /// 显示下载进度通知
  Future<void> showDownloadProgress({
    required String taskId,
    required String title,
    required int progress,
    String? speed,
    String? eta,
  }) async {
    await initialize();

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'download_channel',
          messages.downloadInProgress,
          channelDescription: messages.activeDownloads,
          importance: Importance.low,
          priority: Priority.low,
          showProgress: true,
          maxProgress: 100,
          progress: progress,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
        );

    final NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    String content = '${progress.toStringAsFixed(0)}%';
    if (speed != null) {
      content += ' • $speed';
    }
    if (eta != null) {
      content += ' • ${messages.timeRemaining} $eta';
    }

    final notificationId = taskId.hashCode.abs() % 0x7FFFFFFF;

    await _notifications.show(notificationId, title, content, details,
      payload: 'downloads',
    );
  }

  /// 显示下载完成通知
  Future<void> showDownloadComplete({
    required String taskId,
    required String title,
  }) async {
    await initialize();

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'download_complete_channel',
          messages.downloadCompleted,
          channelDescription: messages.downloadSuccess,
          importance: Importance.high,
          priority: Priority.high,
        );

    final NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    final notificationId = taskId.hashCode.abs() % 0x7FFFFFFF;

    await _notifications.show(
      notificationId,
      messages.downloadCompleted,
      title,
      details,
      payload: 'completed:$taskId',
    );
  }

  /// 显示下载失败通知
  Future<void> showDownloadError({
    required String taskId,
    required String title,
    required String error,
  }) async {
    await initialize();

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'download_error_channel',
          messages.downloadFailed,
          channelDescription: messages.downloadFailed,
          importance: Importance.high,
          priority: Priority.high,
        );

    final NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    final notificationId = taskId.hashCode.abs() % 0x7FFFFFFF;

    await _notifications.show(
      notificationId,
      messages.downloadFailed,
      '$title: $error',
      details,
      payload: taskId.startsWith('facebook-share-') ? 'downloads' : 'history',
    );
  }

  /// 取消指定任务的通知
  Future<void> cancelNotification(String taskId) async {
    final notificationId = taskId.hashCode.abs() % 0x7FFFFFFF;
    await _notifications.cancel(notificationId);
  }
}
