// 添加 URL 对话框
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/providers/providers.dart';
import '../../core/models/models.dart';
import '../../core/services/cookie_service.dart';
import '../../core/utils/app_logger.dart';
import '../../core/utils/permission_helper.dart';
import '../../core/utils/url_utils.dart';
import '../../shared/i18n/app_localizations.dart';
import '../../shared/theme/app_theme.dart';

class AddUrlDialog extends ConsumerStatefulWidget {
  const AddUrlDialog({super.key, this.initialUrl, this.inline = false});

  final String? initialUrl;
  final bool inline;

  @override
  ConsumerState<AddUrlDialog> createState() => _AddUrlDialogState();
}

class _AddUrlDialogState extends ConsumerState<AddUrlDialog>
    with AutomaticKeepAliveClientMixin<AddUrlDialog> {
  @override
  bool get wantKeepAlive => widget.inline;

  late final _urlController = TextEditingController(text: widget.initialUrl);
  bool _isAudioOnly = false;
  bool _isLoading = false;
  bool _isSubmitting = false;
  bool _quickBusy = false;
  VideoInfo? _videoInfo;
  VideoFormat? _selectedFormat;
  String _defaultVideoQuality = '1080p';
  final CookieService _cookieService = CookieService();
  // 解析完成后缓存当前域名是否已有 Cookie，避免在格式列表中对每个 chip 反复异步查询
  bool _hasCookieForDomain = false;
  // 解析成功时锁定的 URL；下载时优先使用，避免用户清空输入框后变成 https://
  String? _parsedUrl;

  bool _shortcutScheduled = false;
  bool _handlingQuickAction = false;
  static const _shareReturnChannel = MethodChannel('com.vidbee.share_return');

  @override
  void initState() {
    super.initState();
    if (widget.inline) {
      ref.listenManual<QuickDownloadRequest?>(quickPasteRequestProvider, (_, request) {
        if (request != null) _scheduleQuickAction();
      }, fireImmediately: true);
    }
  }

  void _scheduleQuickAction() {
    if (_shortcutScheduled || _handlingQuickAction || !widget.inline || _quickBusy) return;
    _shortcutScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _shortcutScheduled = false;
      if (!mounted || _quickBusy || _handlingQuickAction) return;
      final request = ref.read(quickPasteRequestProvider);
      if (request == null) return;
      _handlingQuickAction = true;
      FocusScope.of(context).unfocus();
      _urlController.clear();
      setState(_clearParsedResult);
      final url = extractVideoUrl(request.text);
      if (url == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.sharedUrlMissing)),
        );
        _finishQuickAction();
        return;
      }
      _urlController.value = TextEditingValue(
        text: url,
        selection: TextSelection.collapsed(offset: url.length),
      );
      unawaited(_runQuickAction(request));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _runQuickAction(QuickDownloadRequest request) async {
    try {
      await _quickDownload(returnToSource: request.returnToSource);
    } finally {
      if (mounted) _finishQuickAction();
    }
  }

  void _finishQuickAction() {
    _handlingQuickAction = false;
    ref.read(quickPasteRequestProvider.notifier).state = null;
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.inline) return _buildQuickDownload(context);
    final videoInfo = _videoInfo;
    final loc = AppLocalizations.of(context)!;
    final isGlass = AppTheme.isLiquidGlass(context);

    return AlertDialog(
      icon: isGlass ? const Icon(Icons.add_link_rounded) : null,
      title: Text(loc.addUrl),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 400),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _urlController,
                onChanged: (_) => _invalidateParsedResultIfNeeded(),
                decoration: InputDecoration(
                  hintText: loc.pasteUrl,
                  border: isGlass ? null : const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.link_outlined),
                ),
                autofocus: widget.initialUrl == null,
                maxLines: null,
                enabled: !_isLoading && !_isSubmitting,
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                title: Text(loc.audioOnly),
                value: _isAudioOnly,
                onChanged: _isLoading || _isSubmitting
                    ? null
                    : (value) {
                        setState(() {
                          _isAudioOnly = value;
                          _selectedFormat = _pickDefaultFormat();
                        });
                      },
              ),
              if (_isLoading) ...[
                const SizedBox(height: 16),
                Center(
                  child: Column(
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 8),
                      Text(loc.parsingVideo),
                    ],
                  ),
                ),
              ],
              if (videoInfo != null) ...[
                const SizedBox(height: 16),
                const Divider(),
                const SizedBox(height: 16),
                _buildVideoPreview(videoInfo),
                const SizedBox(height: 16),
                _buildFormatSelector(videoInfo, _selectedFormat),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isLoading || _isSubmitting
              ? null
              : () => Navigator.of(context).pop(),
          child: Text(loc.cancel),
        ),
        if (videoInfo == null)
          FilledButton(
            onPressed: _isLoading ? null : _parseUrl,
            child: _isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(loc.parse),
          )
        else
          FilledButton(
            onPressed: _isLoading || _isSubmitting
                ? null
                : () => _startDownload(videoInfo, _selectedFormat),
            child: Text(loc.download),
          ),
      ],
    );
  }

  Widget _buildQuickDownload(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('quick-download-url'),
          controller: _urlController,
          enabled: !_quickBusy,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.go,
          autocorrect: false,
          enableSuggestions: true,
          onTap: _offerCopiedUrl,
          maxLines: 1,
          onChanged: (_) => _invalidateParsedResultIfNeeded(),
          onSubmitted: (_) => _quickDownload(),
          decoration: InputDecoration(
            hintText: loc.pasteUrl,
            border: const OutlineInputBorder(),
            prefixIcon: const Icon(Icons.link_outlined),
            suffixIcon: IconButton(
              tooltip: loc.pasteUrl,
              onPressed: _quickBusy ? null : _pasteQuickUrl,
              icon: const Icon(Icons.content_paste_rounded),
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('quick-download-button'),
          style: FilledButton.styleFrom(
            textStyle: const TextStyle(
              inherit: false,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            animationDuration: Duration.zero,
          ),
          onPressed: _quickBusy ? null : _quickDownload,
          icon: _quickBusy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.download_rounded),
          label: Text(_quickBusy ? loc.parsingVideo : loc.download),
        ),
      ],
    );
  }

  Future<void> _offerCopiedUrl() async {
    if (_quickBusy || _urlController.text.isNotEmpty) return;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || _quickBusy || _urlController.text.isNotEmpty) return;
      final url = extractVideoUrl(data?.text ?? '');
      if (url == null) return;
      _urlController.value = TextEditingValue(
        text: url,
        selection: TextSelection.collapsed(offset: url.length),
      );
      _invalidateParsedResultIfNeeded();
    } catch (error) {
      AppLogger.debug('Clipboard suggestion unavailable: $error');
    }
  }

  Future<void> _pasteQuickUrl() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || _quickBusy || data?.text == null) return;
    final text = data!.text!.trim();
    if (text.isEmpty) return;
    final url = extractVideoUrl(text) ?? text;
    _urlController.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
    _invalidateParsedResultIfNeeded();
  }

  Future<void> _quickDownload({bool returnToSource = false}) async {
    if (_quickBusy || _urlController.text.trim().isEmpty) return;
    final background = ref.read(backgroundDownloadServiceProvider);
    final lease = 'quick-parse-${identityHashCode(this)}';
    FocusScope.of(context).unfocus();
    setState(() {
      _quickBusy = true;
      _clearParsedResult();
    });
    StreamSubscription<void>? timeout;
    var timedOut = false;
    var returned = false;
    try {
      // Start while the user is still in the app; downloads use the same
      // service, so its wake lock is retained through the queue handoff.
      timeout = background.timeouts.listen((_) => timedOut = true);
      await background.acquire(lease);
      if (!mounted) return;
      if (!await _ensureStoragePermission() || !mounted || timedOut) return;
      if (returnToSource) {
        // The native foreground service and wake lock have been acquired.
        // Keep the activity available if Android cannot return to the source.
        try {
          returned = await _shareReturnChannel.invokeMethod<bool>('returnToSource') ?? false;
        } catch (error) {
          AppLogger.debug('Automatic return unavailable: $error');
        }
      }
      await _parseUrl();
      if (!mounted) return;
      if (timedOut) {
        if (returned) await _notifyShareFailure();
        return;
      }
      final videoInfo = _videoInfo;
      if (videoInfo != null) {
        await _startDownload(videoInfo, _selectedFormat);
      } else if (returned) {
        await _notifyShareFailure();
      }
    } catch (error, stackTrace) {
      AppLogger.error('Quick download failed', error, stackTrace);
      if (!mounted) return;
      if (returned) await _notifyShareFailure();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.downloadFailed)),
      );
    } finally {
      // The broadcast subscription has no asynchronous cancellation work.
      // Never hold the UI busy while a platform cleanup is pending.
      unawaited(timeout?.cancel());
      final cleanup = background.release(lease);
      if (mounted) {
        setState(() {
          _quickBusy = false;
          _isLoading = false;
        });
        if (ref.read(quickPasteRequestProvider) != null) {
          _scheduleQuickAction();
        }
      }
      try {
        await cleanup;
      } catch (error, stackTrace) {
        AppLogger.error('Quick preparation cleanup failed', error, stackTrace);
      }
    }
  }

  Future<void> _notifyShareFailure() async {
    try {
      final notifications = ref.read(notificationServiceProvider);
      final message = AppLocalizations.of(context)!.parseFailedDefault;
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('enable_notification') ?? true)) return;
      await notifications.showDownloadError(
        taskId: 'facebook-share-${DateTime.now().microsecondsSinceEpoch}',
        title: 'Facebook',
        error: message,
      );
    } catch (error, stackTrace) {
      AppLogger.error('Could not notify shared download failure', error, stackTrace);
    }
  }

  Widget _buildVideoPreview(VideoInfo videoInfo) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (videoInfo.thumbnail != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: CachedNetworkImage(
              imageUrl: videoInfo.thumbnail!,
              width: 120,
              height: 68,
              fit: BoxFit.cover,
              errorWidget: (context, url, error) => Container(
                width: 120,
                height: 68,
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: Icon(
                  Icons.videocam_outlined,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              placeholder: (context, url) => Container(
                width: 120,
                height: 68,
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
            ),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                videoInfo.title,
                style: Theme.of(context).textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              if (videoInfo.uploader != null)
                Text(
                  videoInfo.uploader!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (videoInfo.duration != null)
                Text(
                  videoInfo.durationFormatted,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFormatSelector(
    VideoInfo videoInfo,
    VideoFormat? selectedFormat,
  ) {
    final formats = _formatsForMode(videoInfo);

    if (formats.isEmpty) {
      return Text(AppLocalizations.of(context)!.noAvailableFormat);
    }

    final isBilibili = _isBilibili;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _isAudioOnly
              ? AppLocalizations.of(context)!.selectAudioQuality
              : AppLocalizations.of(context)!.selectVideoQuality,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: formats.asMap().entries.map((entry) {
            final index = entry.key;
            final format = entry.value;
            final isSelected = selectedFormat == format;
            // 对于 Bilibili，只有第一个（最高质量）格式需要登录
            final requiresLogin = isBilibili && index == 0;
            final isDisabled = requiresLogin && !_hasCookieForDomain;

            return FilterChip(
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_getFormatLabel(format)),
                  if (requiresLogin) ...[
                    const SizedBox(width: 4),
                    Icon(
                      _hasCookieForDomain ? Icons.verified : Icons.lock,
                      size: 14,
                      color: _hasCookieForDomain
                          ? Colors.green
                          : Theme.of(context).colorScheme.error,
                    ),
                  ],
                ],
              ),
              selected: isSelected,
              onSelected: isDisabled || _isSubmitting
                  ? null
                  : (selected) {
                      if (selected) {
                        setState(() => _selectedFormat = format);
                      }
                    },
            );
          }).toList(),
        ),
        if (!_hasCookieForDomain && isBilibili)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              AppLocalizations.of(context)!.highQualityRequiresLogin,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  String _getFormatLabel(VideoFormat format) {
    final parts = <String>[];

    // 优先显示分辨率或码率
    if (!format.hasVideo) {
      // 音频格式：优先显示比特率
      if (format.tbr != null) {
        parts.add('${format.tbr}k');
      } else if (format.formatNote != null) {
        parts.add(format.formatNote!);
      } else {
        parts.add(AppLocalizations.of(context)!.audio);
      }
    } else {
      // 视频格式：显示分辨率和比特率
      if (format.height != null && format.height! > 0) {
        parts.add('${format.height}p');
      } else if (format.width != null &&
          format.height != null &&
          format.width! > 0 &&
          format.height! > 0) {
        parts.add('${format.width}x${format.height}');
      } else if (format.formatNote != null) {
        parts.add(format.formatNote!);
      }
      // 添加比特率
      if (format.tbr != null) {
        parts.add('${format.tbr}k');
      }
    }

    if (format.ext.isNotEmpty) {
      parts.add(format.ext.toUpperCase());
    }

    if (format.filesize != null) {
      parts.add(_formatFileSize(format.filesize!));
    } else if (format.filesizeApprox != null) {
      parts.add(_formatFileSize(format.filesizeApprox!));
    }

    return parts.isEmpty ? format.formatId : parts.join(' • ');
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  bool _canUseParsedUrl(String parsedUrl) {
    final inputUrl = normalizeVideoUrl(_urlController.text);
    return inputUrl.isEmpty || inputUrl == parsedUrl;
  }

  void _invalidateParsedResultIfNeeded() {
    final parsedUrl = _parsedUrl;
    if (parsedUrl != null && !_canUseParsedUrl(parsedUrl)) {
      setState(_clearParsedResult);
    }
  }

  void _clearParsedResult() {
    _videoInfo = null;
    _selectedFormat = null;
    _parsedUrl = null;
    _hasCookieForDomain = false;
  }

  Future<void> _parseUrl() async {
    var url = _urlController.text.trim();
    if (url.isEmpty) return;

    // 自动补全 URL
    url = normalizeVideoUrl(url);
    if (!isValidHttpUrl(url)) {
      AppLogger.error(
        '解析前 URL 无效: raw=${_urlController.text}, normalized=$url',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.parseFailedDefault),
          duration: const Duration(seconds: 5),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }
    AppLogger.info('用户开始解析 URL: $url');

    setState(() {
      _isLoading = true;
      _clearParsedResult();
    });

    final ytDlpService = ref.read(ytDlpServiceProvider);
    // 获取自定义UA
    final prefs = await SharedPreferences.getInstance();
    final customUA = prefs.getString('custom_ua') ?? '';
    final defaultVideoQuality =
        prefs.getString('default_video_quality') ?? '1080p';
    final videoInfo = await ytDlpService.getVideoInfo(url, customUA: customUA);
    // 标准化为 Cookie 查找域名（如 youtu.be → youtube.com），保证后续
    // hasCookie 与错误提示分支都按同一域名判断
    final domain = _cookieService.cookieLookupDomain(
      _cookieService.extractDomain(url),
    );
    final domainHasCookie = await _cookieService.hasCookie(domain);
    if (videoInfo != null) {
      AppLogger.info(
        '用户解析成功: domain=$domain, hasCookie=$domainHasCookie, '
        'formats=${videoInfo.formats.length}, title=${videoInfo.title}',
      );
    }

    if (mounted) {
      if (!_canUseParsedUrl(url)) {
        setState(() => _isLoading = false);
        return;
      }
      setState(() {
        _isLoading = false;
        _videoInfo = videoInfo;
        _hasCookieForDomain = domainHasCookie;
        // 解析成功时锁定 URL；即使之后输入框被清空，下载仍用此 URL
        _parsedUrl = videoInfo != null ? url : null;
        _defaultVideoQuality = defaultVideoQuality;
        _selectedFormat = _pickDefaultFormat();
      });
      if (videoInfo == null) {
        final hasCookie = await _cookieService.hasCookie(domain);
        AppLogger.error(
          '用户解析失败: domain=$domain, hasCookie=$hasCookie, url=$url',
        );
        if (!mounted) return;
        final loc = AppLocalizations.of(context)!;

        String errorMessage;
        if (domain.contains('douyin.com') || domain.contains('youtube.com')) {
          if (hasCookie) {
            errorMessage = loc.parseFailedExpired;
          } else {
            errorMessage = loc.parseFailedFresh;
          }
        } else if (_cookieService.isBilibiliDomain(domain)) {
          errorMessage = loc.parseFailedBilibili;
        } else {
          errorMessage = loc.parseFailedDefault;
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorMessage),
            duration: const Duration(seconds: 8),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  bool get _isBilibili => _cookieService.isBilibiliDomain(
    _cookieService.extractDomain(_parsedUrl ?? ''),
  );

  List<VideoFormat> _formatsForMode(VideoInfo videoInfo) =>
      _isAudioOnly ? videoInfo.bestAudioFormats : videoInfo.bestVideoFormats;

  VideoFormat? _pickDefaultFormat() {
    final videoInfo = _videoInfo;
    if (videoInfo == null) return null;

    final formats = _formatsForMode(videoInfo);
    final selectableFormats = _isBilibili && !_hasCookieForDomain
        ? formats.skip(1).toList()
        : formats;
    if (selectableFormats.isEmpty) return null;

    return _isAudioOnly
        ? selectableFormats.first
        : _pickDefaultVideoFormat(selectableFormats, _defaultVideoQuality);
  }

  /// 根据默认视频质量设置，从已排序（从高到低）的格式列表中选择最合适的格式。
  /// 选择不超过目标高度的最高画质；若都高于目标，则退回到最低的一个，
  /// 'best' 或无法解析时直接用最高画质（列表首项）。
  VideoFormat _pickDefaultVideoFormat(
    List<VideoFormat> sortedFormats,
    String quality,
  ) {
    if (quality == 'best') return sortedFormats.first;

    final targetHeight = int.tryParse(quality.replaceAll('p', ''));
    if (targetHeight == null) return sortedFormats.first;

    // 列表已按高度从高到低排序，找到第一个 <= 目标高度的格式
    for (final format in sortedFormats) {
      final h = format.height;
      if (h != null && h > 0 && h <= targetHeight) {
        return format;
      }
    }

    // 没有任何格式 <= 目标高度，说明都是更高画质：选最低的那个（列表末项）
    return sortedFormats.last;
  }

  Future<void> _startDownload(
    VideoInfo videoInfo,
    VideoFormat? selectedFormat,
  ) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      await _enqueueDownload(videoInfo, selectedFormat);
    } catch (error, stackTrace) {
      AppLogger.error('提交下载失败', error, stackTrace);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.downloadFailed)),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<bool> _ensureStoragePermission() async {
    final hasPermission =
        await PermissionHelper.checkManageExternalStoragePermission();
    if (!mounted) return false;
    if (hasPermission) return true;
    final loc = AppLocalizations.of(context)!;
    await PermissionHelper.showPermissionDialog(
      context,
      title: loc.needStoragePermission,
      message: loc.storagePermissionMessage,
      onGranted: () async {
        await PermissionHelper.openManageExternalStorageSettings();
      },
    );
    return false;
  }

  Future<void> _enqueueDownload(
    VideoInfo videoInfo,
    VideoFormat? selectedFormat,
  ) async {
    final isAudioOnly = _isAudioOnly;
    if (!await _ensureStoragePermission() ||
        !mounted ||
        _videoInfo != videoInfo ||
        _selectedFormat != selectedFormat ||
        _isAudioOnly != isAudioOnly) {
      return;
    }

    // 优先使用解析时锁定的 URL，避免输入框被清空后变成 https://
    final url = resolveDownloadUrl(
      parsedUrl: _parsedUrl,
      webpageUrl: videoInfo.webpageUrl,
      inputText: _urlController.text,
    );
    if (!isValidHttpUrl(url)) {
      AppLogger.error(
        '下载前 URL 无效: parsed=$_parsedUrl, '
        'webpage=${videoInfo.webpageUrl}, input=${_urlController.text}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.parseFailedDefault),
          duration: const Duration(seconds: 5),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }
    AppLogger.debug('提交下载任务: $url');

    final downloadService = ref.read(downloadServiceProvider);
    final downloadPath = ref.read(downloadPathProvider);

    await downloadService.addTask(
      url: url,
      type: isAudioOnly ? DownloadType.audio : DownloadType.video,
      selectedFormat: selectedFormat,
      title: videoInfo.title,
      thumbnail: videoInfo.thumbnail,
      channel: videoInfo.uploader,
      duration: videoInfo.duration?.toString(),
      // filesize 常为空；优先 filesize，其次近似值，完成后再用落盘实测覆盖
      fileSize: selectedFormat?.filesize ?? selectedFormat?.filesizeApprox,
      downloadPath: downloadPath,
    );

    if (mounted && widget.inline) {
      ref.read(downloadTasksProvider.notifier).state = downloadService
          .getAllTasks();
      setState(() {
        _urlController.clear();
        _clearParsedResult();
      });
      return;
    }

    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      // 刷新任务列表
      ref.read(downloadTasksProvider.notifier).state = downloadService
          .getAllTasks();
      Navigator.of(context).pop();
    }
  }
}
