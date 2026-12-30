import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In zh, this message translates to:
  /// **'BiliBeats'**
  String get appTitle;

  /// No description provided for @navDiscover.
  ///
  /// In zh, this message translates to:
  /// **'发现'**
  String get navDiscover;

  /// No description provided for @navSearch.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get navSearch;

  /// No description provided for @navLibrary.
  ///
  /// In zh, this message translates to:
  /// **'资料库'**
  String get navLibrary;

  /// No description provided for @navSettings.
  ///
  /// In zh, this message translates to:
  /// **'设置'**
  String get navSettings;

  /// No description provided for @searchPlaceholder.
  ///
  /// In zh, this message translates to:
  /// **'搜索歌曲、歌手或粘贴 BV 号'**
  String get searchPlaceholder;

  /// No description provided for @themeToggleTooltip.
  ///
  /// In zh, this message translates to:
  /// **'切换浅色/深色外观'**
  String get themeToggleTooltip;

  /// No description provided for @themeLight.
  ///
  /// In zh, this message translates to:
  /// **'浅色'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In zh, this message translates to:
  /// **'深色'**
  String get themeDark;

  /// No description provided for @themeSystem.
  ///
  /// In zh, this message translates to:
  /// **'跟随系统'**
  String get themeSystem;

  /// No description provided for @localeToggleTooltip.
  ///
  /// In zh, this message translates to:
  /// **'切换界面语言'**
  String get localeToggleTooltip;

  /// No description provided for @localeToggleLabel.
  ///
  /// In zh, this message translates to:
  /// **'EN'**
  String get localeToggleLabel;

  /// No description provided for @localeZh.
  ///
  /// In zh, this message translates to:
  /// **'简体中文'**
  String get localeZh;

  /// No description provided for @localeEn.
  ///
  /// In zh, this message translates to:
  /// **'English'**
  String get localeEn;

  /// No description provided for @localeSystem.
  ///
  /// In zh, this message translates to:
  /// **'跟随系统'**
  String get localeSystem;

  /// No description provided for @loginButton.
  ///
  /// In zh, this message translates to:
  /// **'登录哔哩哔哩'**
  String get loginButton;

  /// No description provided for @profileGuest.
  ///
  /// In zh, this message translates to:
  /// **'未登录'**
  String get profileGuest;

  /// No description provided for @profileLoggedIn.
  ///
  /// In zh, this message translates to:
  /// **'已登录'**
  String get profileLoggedIn;

  /// No description provided for @profileDegraded.
  ///
  /// In zh, this message translates to:
  /// **'登录状态受限'**
  String get profileDegraded;

  /// No description provided for @close.
  ///
  /// In zh, this message translates to:
  /// **'关闭'**
  String get close;

  /// No description provided for @cancel.
  ///
  /// In zh, this message translates to:
  /// **'取消'**
  String get cancel;

  /// No description provided for @confirm.
  ///
  /// In zh, this message translates to:
  /// **'确认'**
  String get confirm;

  /// No description provided for @retry.
  ///
  /// In zh, this message translates to:
  /// **'重试'**
  String get retry;

  /// No description provided for @loading.
  ///
  /// In zh, this message translates to:
  /// **'加载中…'**
  String get loading;

  /// No description provided for @emptyPlaceholder.
  ///
  /// In zh, this message translates to:
  /// **'即将在此呈现'**
  String get emptyPlaceholder;

  /// No description provided for @playerNoTrack.
  ///
  /// In zh, this message translates to:
  /// **'未在播放'**
  String get playerNoTrack;

  /// No description provided for @playerNoArtist.
  ///
  /// In zh, this message translates to:
  /// **'从搜索或资料库选择曲目'**
  String get playerNoArtist;

  /// No description provided for @playerPlay.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get playerPlay;

  /// No description provided for @playerPause.
  ///
  /// In zh, this message translates to:
  /// **'暂停'**
  String get playerPause;

  /// No description provided for @playerPrevious.
  ///
  /// In zh, this message translates to:
  /// **'上一首'**
  String get playerPrevious;

  /// No description provided for @playerNext.
  ///
  /// In zh, this message translates to:
  /// **'下一首'**
  String get playerNext;

  /// No description provided for @playerLike.
  ///
  /// In zh, this message translates to:
  /// **'喜欢'**
  String get playerLike;

  /// No description provided for @playerUnlike.
  ///
  /// In zh, this message translates to:
  /// **'取消喜欢'**
  String get playerUnlike;

  /// No description provided for @playerVolume.
  ///
  /// In zh, this message translates to:
  /// **'音量'**
  String get playerVolume;

  /// No description provided for @playerMute.
  ///
  /// In zh, this message translates to:
  /// **'静音'**
  String get playerMute;

  /// No description provided for @playerUnmute.
  ///
  /// In zh, this message translates to:
  /// **'取消静音'**
  String get playerUnmute;

  /// No description provided for @playerSeek.
  ///
  /// In zh, this message translates to:
  /// **'播放进度'**
  String get playerSeek;

  /// No description provided for @playerLyrics.
  ///
  /// In zh, this message translates to:
  /// **'歌词'**
  String get playerLyrics;

  /// No description provided for @playerQueue.
  ///
  /// In zh, this message translates to:
  /// **'播放队列'**
  String get playerQueue;

  /// No description provided for @playModeSequential.
  ///
  /// In zh, this message translates to:
  /// **'顺序播放'**
  String get playModeSequential;

  /// No description provided for @playModeLoopAll.
  ///
  /// In zh, this message translates to:
  /// **'列表循环'**
  String get playModeLoopAll;

  /// No description provided for @playModeLoopOne.
  ///
  /// In zh, this message translates to:
  /// **'单曲循环'**
  String get playModeLoopOne;

  /// No description provided for @playModeShuffle.
  ///
  /// In zh, this message translates to:
  /// **'随机播放'**
  String get playModeShuffle;

  /// No description provided for @queueTitle.
  ///
  /// In zh, this message translates to:
  /// **'播放队列'**
  String get queueTitle;

  /// No description provided for @queueCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 首'**
  String queueCount(int count);

  /// No description provided for @queueEmpty.
  ///
  /// In zh, this message translates to:
  /// **'播放队列为空'**
  String get queueEmpty;

  /// No description provided for @queueEmptyHint.
  ///
  /// In zh, this message translates to:
  /// **'播放歌曲或将其加入队列后在此管理'**
  String get queueEmptyHint;

  /// No description provided for @queueClear.
  ///
  /// In zh, this message translates to:
  /// **'清空'**
  String get queueClear;

  /// No description provided for @queueRemoveItem.
  ///
  /// In zh, this message translates to:
  /// **'移除'**
  String get queueRemoveItem;

  /// No description provided for @queueNowPlaying.
  ///
  /// In zh, this message translates to:
  /// **'正在播放'**
  String get queueNowPlaying;

  /// No description provided for @searchTitle.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get searchTitle;

  /// No description provided for @searchSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'发现哔哩哔哩音乐、翻唱与分 P 合集'**
  String get searchSubtitle;

  /// No description provided for @searchSubmit.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get searchSubmit;

  /// No description provided for @searchEmpty.
  ///
  /// In zh, this message translates to:
  /// **'输入关键词或 BV 号开始聆听'**
  String get searchEmpty;

  /// No description provided for @searchNoResults.
  ///
  /// In zh, this message translates to:
  /// **'未找到相关曲目'**
  String get searchNoResults;

  /// No description provided for @searchResultsCount.
  ///
  /// In zh, this message translates to:
  /// **'共 {count} 条结果'**
  String searchResultsCount(int count);

  /// No description provided for @searchBvidDetected.
  ///
  /// In zh, this message translates to:
  /// **'已识别 BV 号，正在查询分 P 信息'**
  String get searchBvidDetected;

  /// No description provided for @searchDirectLabel.
  ///
  /// In zh, this message translates to:
  /// **'直达视频'**
  String get searchDirectLabel;

  /// No description provided for @searchPartCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 分 P'**
  String searchPartCount(int count);

  /// No description provided for @searchLookupPages.
  ///
  /// In zh, this message translates to:
  /// **'分 P 列表'**
  String get searchLookupPages;

  /// No description provided for @searchPageItem.
  ///
  /// In zh, this message translates to:
  /// **'P{index} · {title}'**
  String searchPageItem(int index, String title);

  /// No description provided for @searchLoadMore.
  ///
  /// In zh, this message translates to:
  /// **'加载更多'**
  String get searchLoadMore;

  /// No description provided for @searchPlayAll.
  ///
  /// In zh, this message translates to:
  /// **'播放全部'**
  String get searchPlayAll;

  /// No description provided for @searchPlayNext.
  ///
  /// In zh, this message translates to:
  /// **'下一首播放'**
  String get searchPlayNext;

  /// No description provided for @searchAddToQueue.
  ///
  /// In zh, this message translates to:
  /// **'加入队列'**
  String get searchAddToQueue;

  /// No description provided for @searchError.
  ///
  /// In zh, this message translates to:
  /// **'搜索失败，请稍后重试'**
  String get searchError;

  /// No description provided for @searchTabVideos.
  ///
  /// In zh, this message translates to:
  /// **'视频音乐'**
  String get searchTabVideos;

  /// No description provided for @searchTabCollections.
  ///
  /// In zh, this message translates to:
  /// **'UP 合集/多 P'**
  String get searchTabCollections;

  /// No description provided for @searchTabLocal.
  ///
  /// In zh, this message translates to:
  /// **'本地曲库'**
  String get searchTabLocal;

  /// No description provided for @searchCollectionsEmpty.
  ///
  /// In zh, this message translates to:
  /// **'输入关键词搜索 UP 合集或多 P 视频'**
  String get searchCollectionsEmpty;

  /// No description provided for @searchCollectionsNoResults.
  ///
  /// In zh, this message translates to:
  /// **'未找到相关合集'**
  String get searchCollectionsNoResults;

  /// No description provided for @searchCollectionsCount.
  ///
  /// In zh, this message translates to:
  /// **'共 {count} 个合集'**
  String searchCollectionsCount(int count);

  /// No description provided for @searchCollectionKindSeason.
  ///
  /// In zh, this message translates to:
  /// **'合集'**
  String get searchCollectionKindSeason;

  /// No description provided for @searchCollectionKindMultiP.
  ///
  /// In zh, this message translates to:
  /// **'多 P'**
  String get searchCollectionKindMultiP;

  /// No description provided for @searchCollectionTrackCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 首'**
  String searchCollectionTrackCount(int count);

  /// No description provided for @searchCollectionSave.
  ///
  /// In zh, this message translates to:
  /// **'收藏合集'**
  String get searchCollectionSave;

  /// No description provided for @searchCollectionSaved.
  ///
  /// In zh, this message translates to:
  /// **'已收藏'**
  String get searchCollectionSaved;

  /// No description provided for @searchCollectionExpand.
  ///
  /// In zh, this message translates to:
  /// **'展开曲目'**
  String get searchCollectionExpand;

  /// No description provided for @searchCollectionCollapse.
  ///
  /// In zh, this message translates to:
  /// **'收起曲目'**
  String get searchCollectionCollapse;

  /// No description provided for @searchCollectionEmptyTracks.
  ///
  /// In zh, this message translates to:
  /// **'该合集暂无可播放曲目'**
  String get searchCollectionEmptyTracks;

  /// No description provided for @searchLocalHint.
  ///
  /// In zh, this message translates to:
  /// **'即时筛选喜欢、最近播放与自定义歌单中的歌曲、UP 主或 BV 号'**
  String get searchLocalHint;

  /// No description provided for @searchLocalEmpty.
  ///
  /// In zh, this message translates to:
  /// **'输入关键词即时筛选本地曲库'**
  String get searchLocalEmpty;

  /// No description provided for @searchLocalNoResults.
  ///
  /// In zh, this message translates to:
  /// **'本地曲库中未找到匹配曲目'**
  String get searchLocalNoResults;

  /// No description provided for @searchLocalPartialError.
  ///
  /// In zh, this message translates to:
  /// **'部分本地曲库加载失败：{detail}'**
  String searchLocalPartialError(String detail);

  /// No description provided for @searchLocalCount.
  ///
  /// In zh, this message translates to:
  /// **'匹配 {count} 首曲目'**
  String searchLocalCount(int count);

  /// No description provided for @searchLocalClear.
  ///
  /// In zh, this message translates to:
  /// **'清除筛选'**
  String get searchLocalClear;

  /// No description provided for @discoverTitle.
  ///
  /// In zh, this message translates to:
  /// **'发现音乐'**
  String get discoverTitle;

  /// No description provided for @discoverSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'热门榜单、音乐区推荐与无限漫游'**
  String get discoverSubtitle;

  /// No description provided for @discoverRefresh.
  ///
  /// In zh, this message translates to:
  /// **'刷新'**
  String get discoverRefresh;

  /// No description provided for @discoverRoamingTitle.
  ///
  /// In zh, this message translates to:
  /// **'无限漫游'**
  String get discoverRoamingTitle;

  /// No description provided for @discoverRoamingSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'基于当前曲目或精选种子，源源不断发现相似好歌'**
  String get discoverRoamingSubtitle;

  /// No description provided for @discoverRoamingSeedLabel.
  ///
  /// In zh, this message translates to:
  /// **'当前种子：{title}'**
  String discoverRoamingSeedLabel(String title);

  /// No description provided for @discoverRoamingStart.
  ///
  /// In zh, this message translates to:
  /// **'开启漫游'**
  String get discoverRoamingStart;

  /// No description provided for @discoverRoamingStarting.
  ///
  /// In zh, this message translates to:
  /// **'正在开启…'**
  String get discoverRoamingStarting;

  /// No description provided for @discoverRoamingStarted.
  ///
  /// In zh, this message translates to:
  /// **'已为你加入 {count} 首漫游推荐'**
  String discoverRoamingStarted(int count);

  /// No description provided for @discoverRoamingEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂未找到新的漫游推荐'**
  String get discoverRoamingEmpty;

  /// No description provided for @discoverRoamFromTrack.
  ///
  /// In zh, this message translates to:
  /// **'以此曲开启漫游'**
  String get discoverRoamFromTrack;

  /// No description provided for @discoverToplistTitle.
  ///
  /// In zh, this message translates to:
  /// **'热歌榜'**
  String get discoverToplistTitle;

  /// No description provided for @discoverToplistEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂无榜单曲目'**
  String get discoverToplistEmpty;

  /// No description provided for @discoverRegionTitle.
  ///
  /// In zh, this message translates to:
  /// **'音乐区推荐'**
  String get discoverRegionTitle;

  /// No description provided for @discoverRegionEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂无推荐曲目'**
  String get discoverRegionEmpty;

  /// No description provided for @discoverPlayAll.
  ///
  /// In zh, this message translates to:
  /// **'播放全部'**
  String get discoverPlayAll;

  /// No description provided for @discoverLoadMore.
  ///
  /// In zh, this message translates to:
  /// **'加载更多'**
  String get discoverLoadMore;

  /// No description provided for @libraryTitle.
  ///
  /// In zh, this message translates to:
  /// **'资料库'**
  String get libraryTitle;

  /// No description provided for @libraryLikedTab.
  ///
  /// In zh, this message translates to:
  /// **'我喜欢的音乐'**
  String get libraryLikedTab;

  /// No description provided for @libraryRecentTab.
  ///
  /// In zh, this message translates to:
  /// **'最近播放'**
  String get libraryRecentTab;

  /// No description provided for @libraryLikedEmpty.
  ///
  /// In zh, this message translates to:
  /// **'还没有喜欢的歌曲'**
  String get libraryLikedEmpty;

  /// No description provided for @libraryLikedEmptyHint.
  ///
  /// In zh, this message translates to:
  /// **'点击播放器上的爱心图标收藏曲目'**
  String get libraryLikedEmptyHint;

  /// No description provided for @libraryRecentEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂无播放记录'**
  String get libraryRecentEmpty;

  /// No description provided for @libraryRecentEmptyHint.
  ///
  /// In zh, this message translates to:
  /// **'开始播放后将在此记录最近听过的歌曲'**
  String get libraryRecentEmptyHint;

  /// No description provided for @libraryPlayAll.
  ///
  /// In zh, this message translates to:
  /// **'播放全部'**
  String get libraryPlayAll;

  /// No description provided for @libraryRefresh.
  ///
  /// In zh, this message translates to:
  /// **'刷新'**
  String get libraryRefresh;

  /// No description provided for @libraryTrackCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 首曲目'**
  String libraryTrackCount(int count);

  /// No description provided for @authTitle.
  ///
  /// In zh, this message translates to:
  /// **'扫码登录'**
  String get authTitle;

  /// No description provided for @authScanPrompt.
  ///
  /// In zh, this message translates to:
  /// **'请使用哔哩哔哩手机客户端扫描二维码登录'**
  String get authScanPrompt;

  /// No description provided for @authGeneratingQr.
  ///
  /// In zh, this message translates to:
  /// **'正在生成二维码…'**
  String get authGeneratingQr;

  /// No description provided for @authQrLoadError.
  ///
  /// In zh, this message translates to:
  /// **'无法获取二维码，请重试'**
  String get authQrLoadError;

  /// No description provided for @authStatusWaiting.
  ///
  /// In zh, this message translates to:
  /// **'等待扫码…'**
  String get authStatusWaiting;

  /// No description provided for @authStatusScanned.
  ///
  /// In zh, this message translates to:
  /// **'已扫码，请在手机上确认登录'**
  String get authStatusScanned;

  /// No description provided for @authStatusSuccess.
  ///
  /// In zh, this message translates to:
  /// **'登录成功'**
  String get authStatusSuccess;

  /// No description provided for @authStatusExpired.
  ///
  /// In zh, this message translates to:
  /// **'二维码已过期，请刷新重试'**
  String get authStatusExpired;

  /// No description provided for @authStatusUnknown.
  ///
  /// In zh, this message translates to:
  /// **'状态未知，请重试或刷新二维码'**
  String get authStatusUnknown;

  /// No description provided for @authRefreshQr.
  ///
  /// In zh, this message translates to:
  /// **'刷新二维码'**
  String get authRefreshQr;

  /// No description provided for @authLogout.
  ///
  /// In zh, this message translates to:
  /// **'退出登录'**
  String get authLogout;

  /// No description provided for @authAccountSection.
  ///
  /// In zh, this message translates to:
  /// **'账号'**
  String get authAccountSection;

  /// No description provided for @authLoggedInAs.
  ///
  /// In zh, this message translates to:
  /// **'已登录：{name}'**
  String authLoggedInAs(String name);

  /// No description provided for @authUidLabel.
  ///
  /// In zh, this message translates to:
  /// **'UID：{uid}'**
  String authUidLabel(String uid);

  /// No description provided for @authNotLoggedIn.
  ///
  /// In zh, this message translates to:
  /// **'未登录，登录可解锁更高音质与账号同步'**
  String get authNotLoggedIn;

  /// No description provided for @authDegradedNotice.
  ///
  /// In zh, this message translates to:
  /// **'凭据读取受限，当前处于降级模式'**
  String get authDegradedNotice;

  /// No description provided for @settingsTitle.
  ///
  /// In zh, this message translates to:
  /// **'设置'**
  String get settingsTitle;

  /// No description provided for @settingsAppearanceSection.
  ///
  /// In zh, this message translates to:
  /// **'外观'**
  String get settingsAppearanceSection;

  /// No description provided for @settingsThemeLabel.
  ///
  /// In zh, this message translates to:
  /// **'主题模式'**
  String get settingsThemeLabel;

  /// No description provided for @settingsLocaleLabel.
  ///
  /// In zh, this message translates to:
  /// **'界面语言'**
  String get settingsLocaleLabel;

  /// No description provided for @settingsMotionLabel.
  ///
  /// In zh, this message translates to:
  /// **'动态背景'**
  String get settingsMotionLabel;

  /// No description provided for @settingsMotionImmersive.
  ///
  /// In zh, this message translates to:
  /// **'沉浸流光'**
  String get settingsMotionImmersive;

  /// No description provided for @settingsMotionStandard.
  ///
  /// In zh, this message translates to:
  /// **'标准'**
  String get settingsMotionStandard;

  /// No description provided for @settingsMotionReduced.
  ///
  /// In zh, this message translates to:
  /// **'减弱动态'**
  String get settingsMotionReduced;

  /// No description provided for @settingsAudioSection.
  ///
  /// In zh, this message translates to:
  /// **'音频'**
  String get settingsAudioSection;

  /// No description provided for @settingsQualityLabel.
  ///
  /// In zh, this message translates to:
  /// **'首选音质'**
  String get settingsQualityLabel;

  /// No description provided for @settingsQualityStandard.
  ///
  /// In zh, this message translates to:
  /// **'标准'**
  String get settingsQualityStandard;

  /// No description provided for @settingsQualityHigh.
  ///
  /// In zh, this message translates to:
  /// **'高品质'**
  String get settingsQualityHigh;

  /// No description provided for @settingsQualityHiRes.
  ///
  /// In zh, this message translates to:
  /// **'Hi-Res 无损'**
  String get settingsQualityHiRes;

  /// No description provided for @settingsPlaybackSection.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get settingsPlaybackSection;

  /// No description provided for @settingsDefaultPlayModeLabel.
  ///
  /// In zh, this message translates to:
  /// **'默认播放模式'**
  String get settingsDefaultPlayModeLabel;

  /// No description provided for @settingsAboutSection.
  ///
  /// In zh, this message translates to:
  /// **'关于'**
  String get settingsAboutSection;

  /// No description provided for @settingsAboutDescription.
  ///
  /// In zh, this message translates to:
  /// **'优雅的哔哩哔哩桌面音乐播放器'**
  String get settingsAboutDescription;

  /// No description provided for @settingsVersionLabel.
  ///
  /// In zh, this message translates to:
  /// **'版本'**
  String get settingsVersionLabel;

  /// No description provided for @lyricsTitle.
  ///
  /// In zh, this message translates to:
  /// **'歌词'**
  String get lyricsTitle;

  /// No description provided for @lyricsCollapse.
  ///
  /// In zh, this message translates to:
  /// **'收起歌词'**
  String get lyricsCollapse;

  /// No description provided for @lyricsEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂无歌词'**
  String get lyricsEmpty;

  /// No description provided for @lyricsEmptyHint.
  ///
  /// In zh, this message translates to:
  /// **'当前曲目尚未匹配到时间轴歌词'**
  String get lyricsEmptyHint;

  /// No description provided for @lyricsLoading.
  ///
  /// In zh, this message translates to:
  /// **'正在获取歌词…'**
  String get lyricsLoading;

  /// No description provided for @lyricsSourceLabel.
  ///
  /// In zh, this message translates to:
  /// **'来源：{source}'**
  String lyricsSourceLabel(String source);

  /// No description provided for @lyricsOffsetLabel.
  ///
  /// In zh, this message translates to:
  /// **'时间偏移'**
  String get lyricsOffsetLabel;

  /// No description provided for @lyricsNoTrack.
  ///
  /// In zh, this message translates to:
  /// **'播放一首歌曲以查看同步歌词'**
  String get lyricsNoTrack;

  /// No description provided for @lyricsTranslationLabel.
  ///
  /// In zh, this message translates to:
  /// **'译文'**
  String get lyricsTranslationLabel;

  /// No description provided for @lyricsShowTranslation.
  ///
  /// In zh, this message translates to:
  /// **'显示译文'**
  String get lyricsShowTranslation;

  /// No description provided for @lyricsHideTranslation.
  ///
  /// In zh, this message translates to:
  /// **'隐藏译文'**
  String get lyricsHideTranslation;

  /// No description provided for @lyricsInstrumentalHint.
  ///
  /// In zh, this message translates to:
  /// **'纯音乐或暂无同步歌词'**
  String get lyricsInstrumentalHint;

  /// No description provided for @toastDismiss.
  ///
  /// In zh, this message translates to:
  /// **'关闭提示'**
  String get toastDismiss;

  /// No description provided for @toastQueueEnd.
  ///
  /// In zh, this message translates to:
  /// **'已到队列末尾'**
  String get toastQueueEnd;

  /// No description provided for @toastLoginProfileFetchFailed.
  ///
  /// In zh, this message translates to:
  /// **'登录成功，但获取用户信息失败：{detail}'**
  String toastLoginProfileFetchFailed(String detail);

  /// No description provided for @toastCredentialStoreUnavailable.
  ///
  /// In zh, this message translates to:
  /// **'凭据存储不可用：{detail}'**
  String toastCredentialStoreUnavailable(String detail);

  /// No description provided for @toastSessionRestoreFailed.
  ///
  /// In zh, this message translates to:
  /// **'恢复登录状态失败：{detail}'**
  String toastSessionRestoreFailed(String detail);

  /// No description provided for @toastAutoAdvanceFailed.
  ///
  /// In zh, this message translates to:
  /// **'自动切歌失败：{detail}'**
  String toastAutoAdvanceFailed(String detail);

  /// No description provided for @toastConsecutiveErrorsStopped.
  ///
  /// In zh, this message translates to:
  /// **'连续 {count} 首播放失败，已停止自动切歌：{detail}'**
  String toastConsecutiveErrorsStopped(int count, String detail);

  /// No description provided for @toastTrackSkippedOnError.
  ///
  /// In zh, this message translates to:
  /// **'播放失败，已跳过：{detail}'**
  String toastTrackSkippedOnError(String detail);

  /// No description provided for @toastSkipFailed.
  ///
  /// In zh, this message translates to:
  /// **'跳过失败：{detail}'**
  String toastSkipFailed(String detail);

  /// No description provided for @toastPlaybackFailed.
  ///
  /// In zh, this message translates to:
  /// **'播放失败：{detail}'**
  String toastPlaybackFailed(String detail);

  /// No description provided for @errorGeneric.
  ///
  /// In zh, this message translates to:
  /// **'操作未能完成，请重试'**
  String get errorGeneric;

  /// No description provided for @errorWithDetail.
  ///
  /// In zh, this message translates to:
  /// **'操作失败：{message}'**
  String errorWithDetail(String message);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
