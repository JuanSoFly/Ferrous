import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:ferrous/src/rust/frb_generated.dart';
import 'package:ferrous/src/rust/api/pdf.dart';
import 'package:ferrous/app/app_shell.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/data/models/book_adapter.dart';
import 'package:ferrous/data/models/annotation_adapter.dart';
import 'package:ferrous/data/models/collection_adapter.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/data/repositories/library_location_repository.dart';
import 'package:ferrous/data/services/annotation_reminder_platform_service.dart';
import 'package:ferrous/data/services/backup_platform_service.dart';
import 'package:ferrous/data/services/bubble_platform_service.dart';
import 'package:ferrous/data/services/saf_service.dart';
import 'package:provider/provider.dart';
import 'package:flutter_state_notifier/flutter_state_notifier.dart';
import 'package:ferrous/features/annotations/annotation_detail_sheet.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/annotations/utils/annotation_navigation_helper.dart';
import 'package:ferrous/features/settings/theme_controller.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_canvas_root.dart';
import 'package:ferrous/features/reader/reader_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Wire global error handlers into DiagnosticLogger
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    DiagnosticLogger.instance.logError('Flutter', details.exception, details.stack);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    DiagnosticLogger.instance.logError('PlatformDispatcher', error, stack);
    return false;
  };

  DiagnosticLogger.instance.log('App', 'Ferrous initializing');

  // Initialize Hive
  await Hive.initFlutter();
  Hive.registerAdapter(BookAdapter());
  Hive.registerAdapter(AnnotationAdapter());
  Hive.registerAdapter(CollectionAdapter());
  try {
    if (!Hive.isAdapterRegistered(3)) {
      Hive.registerAdapter(ReaderThemeConfigAdapter());
    }
  } catch (e) {
    debugPrint('Failed to register ReaderThemeConfigAdapter: $e');
  }

  await AppCacheService.enforceStartupBudget();
  unawaited(BackupPlatformService().cleanupInterruptedRestoreArtifacts());

  // Initialize repositories
  final bookRepository = BookRepository();
  await bookRepository.init();

  final annotationRepository = AnnotationRepository();
  await annotationRepository.init();

  final collectionRepository = CollectionRepository();
  await collectionRepository.init();

  ReaderThemeRepository readerThemeRepository = ReaderThemeRepository();
  try {
    await readerThemeRepository.init();
  } catch (e) {
    debugPrint('ReaderThemeRepository init failed: $e. Using non-initialized repository.');
    // Repository will use its default config
  }

  final libraryLocationRepository = LibraryLocationRepository(
    bookRepository: bookRepository,
  );
  try {
    await libraryLocationRepository.init();
  } catch (e) {
    debugPrint('LibraryLocationRepository init failed: $e');
  }

  // Initialize shared reader & floating bubble controllers
  final ttsCoordinator = TtsCoordinator();
  final memoryGovernor = ReaderMemoryGovernor();
  final bubblePlatformService = BubblePlatformService();
  final bubbleSettingsController = BubbleSettingsController();
  await bubbleSettingsController.init();

  final bubbleSessionController = BubbleSessionController(
    bookRepository: bookRepository,
    settings: bubbleSettingsController,
    platform: bubblePlatformService,
    ttsCoordinator: ttsCoordinator,
    memoryGovernor: memoryGovernor,
    readerThemeRepository: readerThemeRepository,
  );
  await bubbleSessionController.init();

  // Initialize opt-in daily annotation reminder controller
  final annotationReminderPlatformService = AnnotationReminderPlatformService();
  final annotationReminderController = AnnotationReminderController(
    annotationRepository: annotationRepository,
    bookRepository: bookRepository,
    platform: annotationReminderPlatformService,
  );
  await annotationReminderController.init();

  // Initialize Rust library
  String? initError;
  try {
    await RustLib.init();
    DiagnosticLogger.instance.log('RustLib', 'RustLib successfully initialized');

    // Initialize PDFium path on Android
    if (Platform.isAndroid) {
      try {
        final safService = SafService();
        final nativeLibDir = await safService.getNativeLibraryDir();
        if (nativeLibDir != null) {
          await initPdfium(path: nativeLibDir);
          DiagnosticLogger.instance.log('PDFium', 'PDFium successfully initialized');
        }
      } catch (e, stack) {
        DiagnosticLogger.instance.logError('PDFium', e, stack);
        debugPrint('Failed to initialize PDFium path: $e');
      }
    }
  } catch (e, stack) {
    initError = e.toString();
    DiagnosticLogger.instance.logError('RustLib', e, stack);
  }

  runApp(ReaderApp(
    initError: initError,
    bookRepository: bookRepository,
    annotationRepository: annotationRepository,
    collectionRepository: collectionRepository,
    readerThemeRepository: readerThemeRepository,
    libraryLocationRepository: libraryLocationRepository,
    ttsCoordinator: ttsCoordinator,
    memoryGovernor: memoryGovernor,
    bubbleSettingsController: bubbleSettingsController,
    bubbleSessionController: bubbleSessionController,
    annotationReminderController: annotationReminderController,
  ));
}

class ReaderApp extends StatefulWidget {
  final String? initError;
  final BookRepository bookRepository;
  final AnnotationRepository annotationRepository;
  final CollectionRepository collectionRepository;
  final ReaderThemeRepository readerThemeRepository;
  final LibraryLocationRepository libraryLocationRepository;
  final TtsCoordinator ttsCoordinator;
  final ReaderMemoryGovernor memoryGovernor;
  final BubbleSettingsController bubbleSettingsController;
  final BubbleSessionController bubbleSessionController;
  final AnnotationReminderController annotationReminderController;

  const ReaderApp({
    super.key,
    this.initError,
    required this.bookRepository,
    required this.annotationRepository,
    required this.collectionRepository,
    required this.readerThemeRepository,
    required this.libraryLocationRepository,
    required this.ttsCoordinator,
    required this.memoryGovernor,
    required this.bubbleSettingsController,
    required this.bubbleSessionController,
    required this.annotationReminderController,
  });

  @override
  State<ReaderApp> createState() => _ReaderAppState();
}

class _ReaderAppState extends State<ReaderApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<AppShellState> _appShellKey = GlobalKey<AppShellState>();
  Route<void>? _activeBubbleRoute;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.bubbleSessionController.onNavigateToFullScreenBook =
        _navigateToFullScreenBook;
    widget.bubbleSessionController.addListener(_syncBubbleSurfaceRoute);
    widget.annotationReminderController.onOpenAnnotationRequested =
        _handleOpenAnnotationFromNotification;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncBubbleSurfaceRoute();
      unawaited(
        widget.annotationReminderController.consumePendingLaunchIfAny(),
      );
    });
  }

  @override
  void dispose() {
    widget.bubbleSessionController.removeListener(_syncBubbleSurfaceRoute);
    if (widget.bubbleSessionController.onNavigateToFullScreenBook ==
        _navigateToFullScreenBook) {
      widget.bubbleSessionController.onNavigateToFullScreenBook = null;
    }
    if (widget.annotationReminderController.onOpenAnnotationRequested ==
        _handleOpenAnnotationFromNotification) {
      widget.annotationReminderController.onOpenAnnotationRequested = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused &&
        widget.bubbleSessionController.isExpanded &&
        !widget.bubbleSessionController.isLaunchingExpandedFromMain) {
      widget.bubbleSessionController.handleAppPausedWhileExpanded();
    }
  }

  void _syncBubbleSurfaceRoute() {
    if (!mounted) return;
    final shouldShowExpanded = widget.bubbleSessionController.isExpanded;
    final navigator = _navigatorKey.currentState;
    if (navigator == null) {
      if (shouldShowExpanded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _syncBubbleSurfaceRoute();
        });
      }
      return;
    }

    if (shouldShowExpanded && _activeBubbleRoute == null) {
      final route = PageRouteBuilder<void>(
        settings: const RouteSettings(name: '/bubble_canvas'),
        opaque: true,
        barrierColor: Colors.transparent,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, _, __) => const BubbleCanvasRoot(),
      );
      _activeBubbleRoute = route;
      navigator.push(route).whenComplete(() {
        if (_activeBubbleRoute == route) {
          _activeBubbleRoute = null;
        }
      });
    } else if (!shouldShowExpanded && _activeBubbleRoute != null) {
      final routeToRemove = _activeBubbleRoute!;
      _activeBubbleRoute = null;
      if (routeToRemove.isActive) {
        navigator.removeRoute(routeToRemove);
      }
    }
  }

  void _navigateToFullScreenBook(Book book) {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    if (_activeBubbleRoute != null && _activeBubbleRoute!.isActive) {
      navigator.removeRoute(_activeBubbleRoute!);
      _activeBubbleRoute = null;
    }
    navigator.popUntil((route) => route.isFirst);
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(book: book),
      ),
    );
  }

  void _handleOpenAnnotationFromNotification(AnnotationLaunchRequest request) {
    if (!mounted || widget.initError != null) return;
    final navigator = _navigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleOpenAnnotationFromNotification(request);
      });
      return;
    }

    if (_activeBubbleRoute != null && _activeBubbleRoute!.isActive) {
      navigator.removeRoute(_activeBubbleRoute!);
      _activeBubbleRoute = null;
    }
    navigator.popUntil((route) => route.isFirst);

    final appShellState = _appShellKey.currentState;
    appShellState?.suppressInitialUpdateDialog();
    appShellState?.selectTab(1);
    unawaited(widget.annotationReminderController.markAnnotationsViewedToday());

    final annotation =
        widget.annotationRepository.getAnnotation(request.annotationId);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sheetContext =
          _appShellKey.currentContext ?? _navigatorKey.currentContext;
      if (sheetContext == null) return;

      if (annotation == null) {
        ScaffoldMessenger.maybeOf(sheetContext)?.showSnackBar(
          const SnackBar(
            content: Text('That annotation is no longer in your list.'),
            duration: Duration(seconds: 3),
          ),
        );
        return;
      }

      final book = widget.bookRepository.getBook(annotation.bookId);
      showAnnotationDetailSheet(
        sheetContext,
        annotation,
        book: book,
        onPeekInBook: (book != null &&
                AnnotationNavigationHelper.supportsSafeJump(book))
            ? () => AnnotationNavigationHelper.openAnnotationSafeJump(
                  sheetContext,
                  book,
                  annotation,
                )
            : null,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<BookRepository>.value(value: widget.bookRepository),
        ChangeNotifierProvider<AnnotationRepository>.value(value: widget.annotationRepository),
        ChangeNotifierProvider<CollectionRepository>.value(value: widget.collectionRepository),
        ChangeNotifierProvider<LibraryLocationRepository>.value(value: widget.libraryLocationRepository),
        StateNotifierProvider<DimensionController, DimensionState>(
          create: (_) => DimensionController(),
        ),
        StateNotifierProvider<ThemeController, AppTheme>(
          create: (context) {
            final dimensionController = context.read<DimensionController>();
            return ThemeController(
              onThemeChanged: (theme, {required isUserInitiated}) {
                dimensionController.onThemeChanged(
                  theme,
                  isUserInitiated: isUserInitiated,
                );
                final themeData =
                    AppThemes.themeData[theme] ?? AppThemes.themeData[AppTheme.ferrous]!;
                final ambiance = AppAmbianceTheme.forTheme(theme);
                widget.bubbleSessionController.updateAppTheme(
                  theme,
                  themeData.colorScheme.primary,
                  surfaceColor: ambiance.surface.primarySurface,
                  borderColor: ambiance.surface.activeBorderColor,
                  cornerStyle: ambiance.nativeCornerStyle,
                );
                if (theme == AppTheme.eInk) {
                  final currentConfig = widget.readerThemeRepository.config;
                  final needsPageFlip = !currentConfig.pageFlip ||
                      !currentConfig.showBookSpine;
                  final needsResetTexture = isUserInitiated &&
                      currentConfig.paperTexture != BookTextures.none;
                  if (needsPageFlip || needsResetTexture) {
                    widget.readerThemeRepository.updateConfig(
                      currentConfig.copyWith(
                        pageFlip: true,
                        showBookSpine: true,
                        paperTexture: needsResetTexture
                            ? BookTextures.none
                            : currentConfig.paperTexture,
                      ),
                    );
                  }
                } else if (isUserInitiated &&
                    dimensionController.currentState.autoSyncWithTheme) {
                  final recommended = ambiance.recommendedPaperTexture;
                  if (widget.readerThemeRepository.config.paperTexture !=
                      recommended) {
                    widget.readerThemeRepository.updateConfig(
                      widget.readerThemeRepository.config.copyWith(
                        paperTexture: recommended,
                      ),
                    );
                  }
                }
              },
            );
          },
        ),
        ChangeNotifierProvider<ReaderThemeRepository>.value(
          value: widget.readerThemeRepository,
        ),
        ChangeNotifierProvider<TtsCoordinator>.value(
          value: widget.ttsCoordinator,
        ),
        ChangeNotifierProvider<ReaderMemoryGovernor>.value(
          value: widget.memoryGovernor,
        ),
        ChangeNotifierProvider<BubbleSettingsController>.value(
          value: widget.bubbleSettingsController,
        ),
        ChangeNotifierProvider<BubbleSessionController>.value(
          value: widget.bubbleSessionController,
        ),
        ChangeNotifierProvider<AnnotationReminderController>.value(
          value: widget.annotationReminderController,
        ),
      ],
      child: Builder(builder: (context) {
        final currentTheme = context.watch<AppTheme>();
        final resolvedTheme =
            AppThemes.themeData[currentTheme] ?? AppThemes.themeData[AppTheme.ferrous]!;
        final ambiance = AppAmbianceTheme.forTheme(currentTheme);
        final disableAnimations = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        final themeAnimDuration = (currentTheme == AppTheme.eInk || disableAnimations)
            ? Duration.zero
            : ambiance.motion.themeSwitchDuration;

        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: 'Ferrous',
          theme: resolvedTheme,
          themeAnimationDuration: themeAnimDuration,
          themeAnimationCurve: ambiance.motion.enterCurve,
          home: widget.initError != null
              ? Scaffold(
                  body: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.error_outline,
                              size: 64, color: Colors.red),
                          const SizedBox(height: 16),
                          const Text('Rust Library Init Error',
                              style: TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          Text(widget.initError!, textAlign: TextAlign.center),
                        ],
                      ),
                    ),
                  ),
                )
              : AppShell(key: _appShellKey),
        );
      }),
    );
  }
}
