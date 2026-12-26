import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_state_notifier/flutter_state_notifier.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/constants/dimension_tokens.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/features/library/widgets/dimension_book_views.dart';
import 'package:ferrous/features/library/library_state.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/collections/collections_tab.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/features/library/widgets/book_cover_shimmer.dart';
import 'package:ferrous/core/models/book_format.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/library/widgets/book_view_items.dart';
import 'package:ferrous/features/reader/reader_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/core/widgets/storage_mode_dialog.dart';
import 'package:ferrous/core/widgets/add_to_collection_dialog.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return StateNotifierProvider<LibraryController, LibraryState>(
      create: (context) => LibraryController(
        context.read<BookRepository>(),
        collectionRepository: context.read<CollectionRepository>(),
        annotationRepository: context.read<AnnotationRepository>(),
      ),
      child: const _LibraryView(),
    );
  }
}

class _LibraryView extends StatefulWidget {
  const _LibraryView();

  @override
  State<_LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<_LibraryView> {
  static final TextStyle _baseFiraCode = GoogleFonts.firaCode();

  late TextEditingController _searchController;
  int? _lastThemeSyncRevision;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<LibraryState>();
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final dimensionState = context.watch<DimensionState>();
    final dimensionConfig = dimensionState.config;
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;

    final syncRevision = dimensionState.themeLayoutSyncRevision;
    if (_lastThemeSyncRevision == null) {
      _lastThemeSyncRevision = syncRevision;
    } else if (syncRevision != _lastThemeSyncRevision) {
      _lastThemeSyncRevision = syncRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          controller.setViewMode(BookViewMode.themeDefault);
        }
      });
    }

    // Sync search controller if cleared externally
    if (state.searchQuery.isEmpty && _searchController.text.isNotEmpty) {
      _searchController.clear();
    }

    final hasActiveSearch = _searchController.text.isNotEmpty || state.searchQuery.isNotEmpty;

    final double resolvedSearchRadius =
        ambiance.radius.resolveWithDimension(dimensionConfig.cardRadius);
    final searchRadius = BorderRadius.circular(resolvedSearchRadius);

    final searchHint = isEInk
        ? 'Search library...'
        : ((dimensionConfig.isMonospace || isConsole)
            ? '> search library_'
            : (dimensionConfig.isSerif ? 'Search catalog...' : 'Search library...'));

    return PopScope(
      canPop: !hasActiveSearch && !state.isSelectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          if (state.isSelectionMode) {
            controller.exitSelectionMode();
            return;
          }
          if (hasActiveSearch) {
            _searchController.clear();
            controller.setSearchQuery('');
            FocusScope.of(context).unfocus();
            setState(() {});
          }
        }
      },
      child: DefaultTabController(
        length: 2,
        child: Scaffold(
        appBar: state.isSelectionMode
            ? _buildSelectionAppBar(context, state, controller, isEInk, theme)
            : AppBar(
          titleSpacing: 16,
          title: Container(
            height: 44,
            decoration: BoxDecoration(
              color: ambiance.surface.secondarySurface,
              borderRadius: searchRadius,
              border: Border.all(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : (isConsole || dimensionConfig.cardBorderWidth > 1
                        ? ambiance.surface.activeBorderColor.withValues(alpha: 0.6)
                        : ambiance.surface.borderColor),
                width: ambiance.surface.structuralBorderWidth,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(
                  DimensionIcons.search(dimensionConfig.iconStyle),
                  color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      filled: false,
                      hintText: searchHint,
                      hintStyle: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                        fontFamily: (dimensionConfig.isMonospace || isConsole)
                            ? _baseFiraCode.fontFamily
                            : (dimensionConfig.isSerif ? 'serif' : null),
                        color: isEInk
                            ? EInkTokens.carbonInk.withValues(alpha: 0.65)
                            : theme.colorScheme.onSurface.withValues(alpha: 0.55),
                        fontSize: (dimensionConfig.isMonospace || isConsole) ? 13 : 14,
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                      fontFamily: (dimensionConfig.isMonospace || isConsole)
                          ? _baseFiraCode.fontFamily
                          : (dimensionConfig.isSerif ? 'serif' : null),
                      fontSize: (dimensionConfig.isMonospace || isConsole) ? 13 : 14,
                      color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface,
                    ),
                    onChanged: (value) => controller.setSearchQuery(value),
                  ),
                ),
                if (_searchController.text.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      _searchController.clear();
                      controller.setSearchQuery('');
                      setState(() {});
                    },
                    child: Icon(
                      CupertinoIcons.clear_thick_circled,
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      size: 18,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            IconButton(
              icon: Icon(DimensionIcons.refresh(dimensionConfig.iconStyle)),
              onPressed: state.isLoading
                  ? null
                  : () => controller.rescanFolders(),
              tooltip: "Rescan Folders",
            ),
            IconButton(
              icon: const Icon(Icons.note_add_outlined),
              onPressed: state.isLoading
                  ? null
                  : () => _importFilesAction(context, controller),
              tooltip: "Add Books",
            ),
            IconButton(
              icon: Icon(DimensionIcons.addFolder(dimensionConfig.iconStyle)),
              onPressed: state.isLoading
                  ? null
                  : () async {
                      final mode = await StorageModeDialog.show(
                        context,
                        targetType: StorageTargetType.folder,
                      );
                      if (mode != null && context.mounted) {
                        controller.pickAndScanDirectory(mode);
                      }
                    },
              tooltip: "Add Folder",
            ),
            const SizedBox(width: 6),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(48),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                height: 36,
                padding: (isEInk || isConsole) ? EdgeInsets.zero : const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: ambiance.surface.secondarySurface,
                  borderRadius: BorderRadius.circular(
                    ambiance.radius.resolveWithDimension(AppRadius.sm),
                  ),
                  border: Border.all(
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : ambiance.surface.borderColor,
                    width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
                  ),
                ),
                child: TabBar(
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
                    borderRadius: (isEInk || isConsole)
                        ? BorderRadius.zero
                        : BorderRadius.circular(
                            (ambiance.radius.resolveWithDimension(AppRadius.sm) - 2)
                                .clamp(2.0, 14.0),
                          ),
                  ),
                  labelColor: isEInk ? EInkTokens.paperSurface : theme.colorScheme.onPrimary,
                  unselectedLabelColor: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  labelStyle: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                    fontFamily: (dimensionConfig.isMonospace || isConsole)
                        ? _baseFiraCode.fontFamily
                        : (dimensionConfig.isSerif ? 'serif' : null),
                    fontWeight: FontWeight.bold,
                    fontSize: (dimensionConfig.isMonospace || isConsole) ? 12 : 13,
                  ),
                  unselectedLabelStyle: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                    fontFamily: (dimensionConfig.isMonospace || isConsole)
                        ? _baseFiraCode.fontFamily
                        : (dimensionConfig.isSerif ? 'serif' : null),
                    fontWeight: FontWeight.w500,
                    fontSize: (dimensionConfig.isMonospace || isConsole) ? 12 : 13,
                  ),
                  dividerColor: Colors.transparent,
                  tabs: [
                    Tab(text: (dimensionConfig.isMonospace || isConsole) && !isEInk ? "[BOOKS]" : "Books"),
                    Tab(text: (dimensionConfig.isMonospace || isConsole) && !isEInk ? "[COLLECTIONS]" : "Collections"),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: AmbianceViewportBackdrop(
          child: TabBarView(
            children: [
              _buildBooksTab(context, state, controller),
              const CollectionsTab(),
            ],
          ),
        ),
      ),
    ),
  );
}

  Widget _buildBooksTab(BuildContext context, LibraryState state, LibraryController controller) {
    final theme = Theme.of(context);
    final dimensionConfig = context.watch<DimensionState>().config;
    if (state.isLoading) {
      return _buildLoadingSkeleton(context, state);
    }
    
    if (state.error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
              const SizedBox(height: 16),
              Text(
                'Error: ${state.error}',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ),
        ),
      );
    }
    
    if (state.books.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.auto_stories,
                size: 80, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4)),
            const SizedBox(height: 20),
            Text(
              'Your Library is Empty',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Add files or a folder to scan for supported books.',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ElevatedButton.icon(
                  icon: const Icon(Icons.note_add_outlined),
                  label: const Text("Add Books"),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => _importFilesAction(context, controller),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text("Add Folder"),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () async {
                    final mode = await StorageModeDialog.show(
                      context,
                      targetType: StorageTargetType.folder,
                    );
                    if (mode != null && context.mounted) {
                      controller.pickAndScanDirectory(mode);
                    }
                  },
                ),
              ],
            )
          ],
        ),
      );
    }
    
    final displayedBooks = state.filteredBooks;
    final continueReadingBooks = state.continueReadingBooks;
    final isEInk = context.watch<AppTheme>() == AppTheme.eInk;
    final showingBentoHero = state.viewMode == BookViewMode.themeDefault &&
        dimensionConfig.cardStyle == DimensionCardStyle.bentoShowcase;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final carouselHeadroom = ((textScale - 1.0).clamp(0.0, 1.0) * 48).ceilToDouble();

    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _buildSortFilterBar(
            context,
            state,
            controller,
            displayedBookCount: displayedBooks.length,
            isEInk: isEInk,
          ),
        ),
        if (state.isGeneratingCovers)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: theme.colorScheme.primary.withValues(alpha: 0.15),
                    width: 1,
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Generating covers…',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (continueReadingBooks.isNotEmpty && !showingBentoHero)
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
                  child: Text(
                    dimensionConfig.isMonospace
                        ? "> BUFFER // ACTIVE_READS"
                        : (dimensionConfig.isSerif ? "Current Folios" : "Continue Reading"),
                    style: dimensionConfig.isMonospace
                        ? _baseFiraCode.copyWith(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                            color: theme.colorScheme.primary,
                          )
                        : theme.textTheme.titleMedium?.copyWith(
                            fontFamily: dimensionConfig.isSerif ? 'serif' : null,
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                            letterSpacing: -0.2,
                          ),
                  ),
                ),
                SizedBox(
                  height: 310 + carouselHeadroom,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: continueReadingBooks.length,
                    itemBuilder: (context, index) {
                      final book = continueReadingBooks[index];
                      return SizedBox(
                        width: 156,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: BookLargeCard(
                            key: ValueKey('continue_${book.id}'),
                            book: book,
                            isEInk: isEInk,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                  child: Divider(height: 1, thickness: 1),
                ),
              ],
            ),
          ),
        _buildBooksSliver(context, state, controller, displayedBooks, isEInk: isEInk),
      ],
    );
  }

  Widget _buildLoadingSkeleton(BuildContext context, LibraryState state) {
    final theme = Theme.of(context);
    return CustomScrollView(
      slivers: [
        if (state.statusMessage != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: theme.colorScheme.primary.withValues(alpha: 0.2),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        state.statusMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 28),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 270,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) => _buildBookCardSkeleton(theme, index),
              childCount: 6,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBookCardSkeleton(ThemeData theme, int index) {
    final isDark = theme.brightness == Brightness.dark;
    final placeholderColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BookCoverShimmer(
            title: 'Skeleton Placeholder $index',
            height: 180,
            width: double.infinity,
          ),
          Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 14,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: placeholderColor,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  height: 12,
                  width: 90,
                  decoration: BoxDecoration(
                    color: placeholderColor,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  height: 16,
                  width: 44,
                  decoration: BoxDecoration(
                    color: placeholderColor,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }


  Widget _buildSortFilterBar(
    BuildContext context,
    LibraryState state,
    LibraryController controller, {
    required int displayedBookCount,
    required bool isEInk,
  }) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final pillRadius = ambiance.radius.pill;
    final pillDuration = ambiance.motion.effectiveDuration(
      context,
      ambiance.motion.microDuration,
    );
    final pillStyle = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
      color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface,
      fontSize: 13,
    );
    final pillBorderColor = isEInk
        ? EInkTokens.carbonInk
        : ambiance.surface.borderColor;
    final pillBg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.surface.primarySurface;
    final primaryColor = isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

    // Check if any filters are active
    final hasActiveFilters = state.selectedFormats.isNotEmpty ||
        state.filterNoAuthor ||
        state.filterNoCollection ||
        state.filterUnread;

    return Padding(
      padding: EdgeInsets.fromLTRB(isEInk ? 12 : 16, 8, isEInk ? 12 : 16, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Padding(
                padding: EdgeInsets.only(right: isEInk ? 6 : 0),
                child: Row(
                  children: [
                    // Split Sort Trigger: label opens sheet, arrow toggles direction in one tap
                    AnimatedContainer(
                      duration: pillDuration,
                      curve: ambiance.motion.enterCurve,
                      decoration: BoxDecoration(
                        color: pillBg,
                        borderRadius: BorderRadius.circular(pillRadius),
                        border: Border.all(
                          color: pillBorderColor,
                          width: ambiance.surface.hairlineBorderWidth,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            onTap: () => _showSortBottomSheet(context, controller),
                            borderRadius: BorderRadius.horizontal(
                              left: Radius.circular(pillRadius),
                            ),
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                isEInk ? 8 : 12,
                                isEInk ? 5 : 6,
                                isEInk ? 6 : 8,
                                isEInk ? 5 : 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.sort,
                                    size: 16,
                                    color: primaryColor,
                                  ),
                                  SizedBox(width: isEInk ? 4 : 6),
                                  Text(_getSortLabel(state.sortBy), style: pillStyle),
                                ],
                              ),
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 18,
                            color: pillBorderColor,
                          ),
                          Tooltip(
                            message: state.sortOrder == SortOrder.ascending
                                ? 'Ascending (tap to reverse)'
                                : 'Descending (tap to reverse)',
                            child: InkWell(
                              key: const ValueKey('sort_direction_quick_toggle'),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                controller.toggleSortOrder();
                              },
                              borderRadius: BorderRadius.horizontal(
                                right: Radius.circular(pillRadius),
                              ),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: isEInk ? 7 : 8,
                                  vertical: isEInk ? 6 : 7,
                                ),
                                child: Icon(
                                  state.sortOrder == SortOrder.ascending
                                      ? Icons.arrow_upward
                                      : Icons.arrow_downward,
                                  size: 14,
                                  color: primaryColor,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: isEInk ? 6 : 8),
                    // Filter Trigger
                    InkWell(
                      onTap: () => _showFilterDialog(context, state, controller),
                      borderRadius: BorderRadius.circular(pillRadius),
                      child: AnimatedContainer(
                        duration: pillDuration,
                        curve: ambiance.motion.enterCurve,
                        padding: EdgeInsets.symmetric(
                          horizontal: isEInk ? 8 : 12,
                          vertical: isEInk ? 5 : 6,
                        ),
                        decoration: BoxDecoration(
                          color: isEInk
                              ? EInkTokens.paperSurface
                              : (hasActiveFilters
                                  ? primaryColor.withValues(alpha: 0.16)
                                  : pillBg),
                          borderRadius: BorderRadius.circular(pillRadius),
                          border: Border.all(
                            color: hasActiveFilters
                                ? ambiance.surface.activeBorderColor
                                : pillBorderColor,
                            width: hasActiveFilters
                                ? ambiance.surface.structuralBorderWidth
                                : ambiance.surface.hairlineBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.filter_alt,
                              size: 16,
                              color: isEInk
                                  ? EInkTokens.carbonInk
                                  : (hasActiveFilters
                                      ? primaryColor
                                      : theme.colorScheme.onSurface.withValues(alpha: 0.72)),
                            ),
                            SizedBox(width: isEInk ? 4 : 6),
                            Text(
                              'Filter',
                              style: pillStyle.copyWith(
                                color: isEInk
                                    ? EInkTokens.carbonInk
                                    : (hasActiveFilters
                                        ? primaryColor
                                        : theme.colorScheme.onSurface),
                              ),
                            ),
                            if (hasActiveFilters) ...[
                              const SizedBox(width: 4),
                              Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: primaryColor,
                                  shape: (isEInk || ambiance.appTheme == AppTheme.console)
                                      ? BoxShape.rectangle
                                      : BoxShape.circle,
                                  borderRadius:
                                      (isEInk || ambiance.appTheme == AppTheme.console)
                                          ? BorderRadius.circular(2)
                                          : null,
                                ),
                                child: Text(
                                  '${(state.selectedFormats.length + (state.filterNoAuthor ? 1 : 0) + (state.filterNoCollection ? 1 : 0) + (state.filterUnread ? 1 : 0))}',
                                  style: TextStyle(
                                    fontSize: 9,
                                    color: isEInk
                                        ? EInkTokens.paperSurface
                                        : theme.colorScheme.onPrimary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ]
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: isEInk ? 6 : 8),
                    // View Trigger
                    InkWell(
                      onTap: () => _showViewModeBottomSheet(context, controller),
                      borderRadius: BorderRadius.circular(pillRadius),
                      child: AnimatedContainer(
                        duration: pillDuration,
                        curve: ambiance.motion.enterCurve,
                        padding: EdgeInsets.symmetric(
                          horizontal: isEInk ? 8 : 12,
                          vertical: isEInk ? 5 : 6,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(pillRadius),
                          border: Border.all(
                            color: pillBorderColor,
                            width: ambiance.surface.hairlineBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              state.viewMode.icon,
                              size: 16,
                              color: primaryColor,
                            ),
                            SizedBox(width: isEInk ? 4 : 6),
                            Text('View', style: pillStyle),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(width: isEInk ? 6 : 8),
          Text(
            '$displayedBookCount books',
            style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
              color: isEInk
                  ? EInkTokens.secondaryInk
                  : theme.colorScheme.onSurface.withValues(alpha: 0.65),
              fontSize: 12,
              fontWeight: isEInk ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  void _showFilterDialog(BuildContext context, LibraryState state, LibraryController controller) {
    final collectionRepo = context.read<CollectionRepository>();
    final collections = collectionRepo.getAllCollections();
    final bookIdsInCollections = collections.expand((c) => c.bookIds).toSet();

    Set<String> tempSelectedFormats = Set<String>.from(state.selectedFormats);
    bool tempFilterNoAuthor = state.filterNoAuthor;
    bool tempFilterNoCollection = state.filterNoCollection;
    bool tempFilterUnread = state.filterUnread;

    final formats = BookFormat.values
        .where((f) => f != BookFormat.unknown)
        .map((f) => f.formatString)
        .toList();

    showAmbianceDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final theme = Theme.of(dialogCtx);
        final ambiance = dialogCtx.ambiance;
        final isEInk = ambiance.isEInk;
        final primary = isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
        final onPrimary = isEInk ? EInkTokens.paperSurface : theme.colorScheme.onPrimary;
        final controlRadius = BorderRadius.circular(ambiance.radius.control);

        return StatefulBuilder(
          builder: (dialogCtx, setModalState) {
            final tempFilteredList = state.books.where((book) {
              if (tempSelectedFormats.isNotEmpty &&
                  !tempSelectedFormats.contains(book.format.toLowerCase())) {
                return false;
              }
              if (tempFilterNoAuthor &&
                  !(book.author.isEmpty ||
                      book.author.toLowerCase() == 'unknown author')) {
                return false;
              }
              if (tempFilterNoCollection && bookIdsInCollections.contains(book.id)) {
                return false;
              }
              if (tempFilterUnread && book.progress != 0.0) {
                return false;
              }
              return true;
            }).toList();
            final matchCount = tempFilteredList.length;

            Widget filterChip({
              required String label,
              required bool isSelected,
              required VoidCallback onTap,
              EdgeInsetsGeometry? padding,
              bool centered = false,
            }) {
              final bg = isSelected
                  ? primary
                  : ambiance.surface.secondarySurface;
              final fg = isSelected
                  ? onPrimary
                  : (isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface);
              final border = isSelected
                  ? primary
                  : (isEInk ? EInkTokens.carbonInk : ambiance.surface.borderColor);

              return InkWell(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap();
                },
                borderRadius: controlRadius,
                child: AnimatedContainer(
                  duration: ambiance.motion.effectiveDuration(
                    dialogCtx,
                    ambiance.motion.microDuration,
                  ),
                  alignment: centered ? Alignment.center : null,
                  padding: padding,
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: controlRadius,
                    border: Border.all(
                      color: border,
                      width: isSelected
                          ? ambiance.surface.structuralBorderWidth
                          : ambiance.surface.hairlineBorderWidth,
                    ),
                  ),
                  child: Text(
                    label,
                    style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                      color: fg,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                      fontSize: centered ? 12 : 13,
                    ),
                  ),
                ),
              );
            }

            return AmbianceDialogFrame(
              title: const Text('Filter'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GridView.count(
                    shrinkWrap: true,
                    crossAxisCount: 3,
                    childAspectRatio: 2.3,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    physics: const NeverScrollableScrollPhysics(),
                    children: formats.map((f) {
                      final isSelected = tempSelectedFormats.contains(f);
                      return filterChip(
                        label: f.toUpperCase(),
                        isSelected: isSelected,
                        centered: true,
                        onTap: () => setModalState(() {
                          if (isSelected) {
                            tempSelectedFormats.remove(f);
                          } else {
                            tempSelectedFormats.add(f);
                          }
                        }),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  const AmbianceDivider(),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      filterChip(
                        label: 'No author',
                        isSelected: tempFilterNoAuthor,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        onTap: () => setModalState(
                          () => tempFilterNoAuthor = !tempFilterNoAuthor,
                        ),
                      ),
                      filterChip(
                        label: 'No collection',
                        isSelected: tempFilterNoCollection,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        onTap: () => setModalState(
                          () => tempFilterNoCollection = !tempFilterNoCollection,
                        ),
                      ),
                      filterChip(
                        label: 'Unread',
                        isSelected: tempFilterUnread,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        onTap: () => setModalState(
                          () => tempFilterUnread = !tempFilterUnread,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const AmbianceDivider(),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '$matchCount ${matchCount == 1 ? 'match' : 'matches'}',
                        style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      Row(
                        children: [
                          AmbianceActionButton(
                            label: 'Cancel',
                            compact: true,
                            onPressed: () => Navigator.pop(dialogCtx),
                          ),
                          const SizedBox(width: 8),
                          AmbianceActionButton(
                            label: 'Apply',
                            isPrimary: true,
                            compact: true,
                            onPressed: () {
                              controller.applyFilters(
                                selectedFormats: tempSelectedFormats,
                                filterNoAuthor: tempFilterNoAuthor,
                                filterNoCollection: tempFilterNoCollection,
                                filterUnread: tempFilterUnread,
                                bookIdsInCollections: bookIdsInCollections,
                              );
                              Navigator.pop(dialogCtx);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _showSortBottomSheet(BuildContext context, LibraryController controller) {
    showAmbianceModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final ambiance = ctx.ambiance;
        final isEInk = ambiance.isEInk;
        final primary = isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

        return StateNotifierBuilder<LibraryState>(
          stateNotifier: controller,
          builder: (ctx, liveState, _) {
            final isAscending = liveState.sortOrder == SortOrder.ascending;
            return SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      isEInk ? 16 : 20,
                      isEInk ? 12 : 4,
                      isEInk ? 16 : 16,
                      12,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : ambiance.surface.dividerColor,
                          width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Sort by',
                          style: (theme.textTheme.titleMedium ?? const TextStyle())
                              .copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: 18,
                            color: isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                        InkWell(
                          key: const ValueKey('sort_sheet_direction_toggle'),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            controller.toggleSortOrder();
                          },
                          borderRadius: BorderRadius.circular(ambiance.radius.control),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: ambiance.surface.secondarySurface,
                              borderRadius:
                                  BorderRadius.circular(ambiance.radius.control),
                              border: Border.all(
                                color: isEInk
                                    ? EInkTokens.carbonInk
                                    : ambiance.surface.borderColor,
                                width: ambiance.surface.hairlineBorderWidth,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isAscending
                                      ? Icons.arrow_upward
                                      : Icons.arrow_downward,
                                  size: 14,
                                  color: primary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  isAscending ? 'Ascending' : 'Descending',
                                  style: (theme.textTheme.bodySmall ??
                                          const TextStyle())
                                      .copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    color: primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      physics: const ClampingScrollPhysics(),
                      children: SortType.values.map((type) {
                        final isSelected = liveState.sortBy == type;
                        void handleTap() {
                          HapticFeedback.selectionClick();
                          if (isSelected) {
                            controller.toggleSortOrder();
                          } else {
                            controller.setSortBy(
                              type,
                              order: defaultSortOrderFor(type),
                            );
                            Navigator.pop(ctx);
                          }
                        }

                        if (isEInk) {
                          return _KindleSheetOptionRow(
                            icon: _getSortIcon(type),
                            label: _getSortLabel(type),
                            isSelected: isSelected,
                            trailingIcon: isAscending
                                ? Icons.arrow_upward
                                : Icons.arrow_downward,
                            onTap: handleTap,
                          );
                        }
                        final isConsole = ambiance.appTheme == AppTheme.console;
                        final label = _getSortLabel(type);
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border(
                              left: BorderSide(
                                color: isSelected ? primary : Colors.transparent,
                                width: 3.0,
                              ),
                            ),
                          ),
                          child: ListTile(
                            tileColor: isSelected
                                ? primary.withValues(alpha: 0.08)
                                : Colors.transparent,
                            leading: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? primary.withValues(alpha: 0.16)
                                    : ambiance.surface.secondarySurface,
                                borderRadius: BorderRadius.circular(
                                  ambiance.radius.control,
                                ),
                                border: Border.all(
                                  color: isSelected
                                      ? ambiance.surface.activeBorderColor
                                      : ambiance.surface.borderColor,
                                  width: ambiance.surface.hairlineBorderWidth,
                                ),
                              ),
                              child: Icon(
                                _getSortIcon(type),
                                size: 18,
                                color: isSelected
                                    ? primary
                                    : theme.colorScheme.onSurface
                                        .withValues(alpha: 0.72),
                              ),
                            ),
                            title: Text(
                              isConsole ? label.toUpperCase() : label,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: isSelected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: isSelected
                                    ? primary
                                    : theme.colorScheme.onSurface,
                              ),
                            ),
                            trailing: isSelected
                                ? Icon(
                                    isAscending
                                        ? Icons.arrow_upward
                                        : Icons.arrow_downward,
                                    color: primary,
                                    size: 20,
                                  )
                                : null,
                            onTap: handleTap,
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String _getSortLabel(SortType type) {
    switch (type) {
      case SortType.name:
        return 'Name';
      case SortType.fileName:
        return 'File Name';
      case SortType.fileFormat:
        return 'File Format';
      case SortType.fileSize:
        return 'File Size';
      case SortType.modifiedTime:
        return 'Modified Time';
      case SortType.dateRead:
        return 'Date Read';
    }
  }

  IconData _getSortIcon(SortType type) {
    switch (type) {
      case SortType.name:
        return Icons.title;
      case SortType.fileName:
        return Icons.description;
      case SortType.fileFormat:
        return Icons.extension;
      case SortType.fileSize:
        return Icons.insert_drive_file;
      case SortType.modifiedTime:
        return Icons.update;
      case SortType.dateRead:
        return Icons.history;
    }
  }

  void _showViewModeBottomSheet(BuildContext context, LibraryController controller) {
    final dimensionConfig = context.read<DimensionState>().config;

    showAmbianceModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final ambiance = ctx.ambiance;
        final isEInk = ambiance.isEInk;
        final primary = isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

        return StateNotifierBuilder<LibraryState>(
          stateNotifier: controller,
          builder: (ctx, liveState, _) {
            return SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      isEInk ? 16 : 20,
                      isEInk ? 12 : 4,
                      isEInk ? 16 : 16,
                      12,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : ambiance.surface.dividerColor,
                          width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Text(
                          'View',
                          style: (theme.textTheme.titleMedium ?? const TextStyle())
                              .copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: 18,
                            color: isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      physics: const ClampingScrollPhysics(),
                      children: BookViewMode.values.map((mode) {
                        final isSelected = liveState.viewMode == mode;
                        final label = mode.labelForDimension(dimensionConfig);
                        if (isEInk) {
                          return _KindleSheetOptionRow(
                            icon: mode.icon,
                            label: label,
                            isSelected: isSelected,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              controller.setViewMode(mode);
                              Navigator.pop(ctx);
                            },
                          );
                        }
                        final isConsole = ambiance.appTheme == AppTheme.console;
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border(
                              left: BorderSide(
                                color: isSelected ? primary : Colors.transparent,
                                width: 3.0,
                              ),
                            ),
                          ),
                          child: ListTile(
                            tileColor: isSelected
                                ? primary.withValues(alpha: 0.08)
                                : Colors.transparent,
                            leading: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? primary.withValues(alpha: 0.16)
                                    : ambiance.surface.secondarySurface,
                                borderRadius: BorderRadius.circular(
                                  ambiance.radius.control,
                                ),
                                border: Border.all(
                                  color: isSelected
                                      ? ambiance.surface.activeBorderColor
                                      : ambiance.surface.borderColor,
                                  width: ambiance.surface.hairlineBorderWidth,
                                ),
                              ),
                              child: Icon(
                                mode.icon,
                                size: 18,
                                color: isSelected
                                    ? primary
                                    : theme.colorScheme.onSurface
                                        .withValues(alpha: 0.72),
                              ),
                            ),
                            title: Text(
                              isConsole ? label.toUpperCase() : label,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: isSelected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: isSelected
                                    ? primary
                                    : theme.colorScheme.onSurface,
                              ),
                            ),
                            trailing: isSelected
                                ? AmbianceSelectionCheckbox(
                                    isSelected: true,
                                    ambianceOverride: ambiance,
                                  )
                                : null,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              controller.setViewMode(mode);
                              Navigator.pop(ctx);
                            },
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildBooksSliver(
    BuildContext context,
    LibraryState state,
    LibraryController controller,
    List<Book> displayedBooks, {
    required bool isEInk,
  }) {
    final dimensionConfig = context.watch<DimensionState>().config;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final textHeadroom = ((textScale - 1.0).clamp(0.0, 1.0) * 60).ceilToDouble();

    switch (state.viewMode) {
      case BookViewMode.themeDefault:
        return DimensionBookView(
          books: displayedBooks,
          config: dimensionConfig,
          splitPendingBook: state.splitPendingBook,
          isEInk: isEInk,
          onTap: (book) => BookItemActionHandler.handleTap(context, book, controller),
          onLongPress: (book) => BookItemActionHandler.handleLongPress(context, book, controller),
          onMorePressed: (book) => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
        );
      case BookViewMode.extraLargeIcons:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.crossAxisExtent;
            final crossAxisCount = width > 900 ? 3 : (width >= 600 ? 2 : 1);
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 16,
                  crossAxisSpacing: 16,
                  mainAxisExtent: 415 + textHeadroom,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookExtraLargeCard(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            );
          },
        );
      case BookViewMode.largeIcons:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.crossAxisExtent;
            final crossAxisCount = width > 900 ? 4 : (width >= 600 ? 3 : 2);
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 28),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  mainAxisExtent: 315 + textHeadroom,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookLargeCard(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            );
          },
        );
      case BookViewMode.mediumIcons:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.crossAxisExtent;
            final crossAxisCount = width >= 600 ? 5 : 3;
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 28),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  mainAxisExtent: 236 + (textHeadroom * 0.75).ceilToDouble(),
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookMediumCard(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            );
          },
        );
      case BookViewMode.smallIcons:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.crossAxisExtent;
            final crossAxisCount = width > 900 ? 7 : (width >= 600 ? 6 : 4);
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 28),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  mainAxisExtent: 132 + (textHeadroom * 0.4).ceilToDouble(),
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookSmallCard(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            );
          },
        );
      case BookViewMode.list:
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 28),
          sliver: SliverFixedExtentList(
            itemExtent: 72 + (textHeadroom * 0.4).ceilToDouble(),
            delegate: SliverChildBuilderDelegate(
              (context, index) => BookListItem(
                key: ValueKey(displayedBooks[index].id),
                book: displayedBooks[index],
                isEInk: isEInk,
              ),
              childCount: displayedBooks.length,
            ),
          ),
        );
      case BookViewMode.details:
        final now = DateTime.now();
        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(child: BookDetailsHeader(isEInk: isEInk)),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(0, 4, 0, 28),
              sliver: SliverFixedExtentList(
                itemExtent: 58 + (textHeadroom * 0.35).ceilToDouble(),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookDetailsItem(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                    now: now,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            ),
          ],
        );
      case BookViewMode.tiles:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount = constraints.crossAxisExtent >= 600 ? 2 : 1;
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 28),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  mainAxisExtent: 102 + (textHeadroom * 0.7).ceilToDouble(),
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => BookTileItem(
                    key: ValueKey(displayedBooks[index].id),
                    book: displayedBooks[index],
                    isEInk: isEInk,
                  ),
                  childCount: displayedBooks.length,
                ),
              ),
            );
          },
        );
      case BookViewMode.content:
        final now = DateTime.now();
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 28),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) => BookContentItem(
                key: ValueKey(displayedBooks[index].id),
                book: displayedBooks[index],
                isEInk: isEInk,
                now: now,
              ),
              childCount: displayedBooks.length,
            ),
          ),
        );
    }
  }

  PreferredSizeWidget _buildSelectionAppBar(
    BuildContext context,
    LibraryState state,
    LibraryController controller,
    bool isEInk,
    ThemeData theme,
  ) {
    final count = state.selectedCount;
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.close),
        onPressed: controller.exitSelectionMode,
        tooltip: "Cancel Selection",
      ),
      title: Text(
        '$count selected',
        style: isEInk
            ? GoogleFonts.robotoSlab(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF1A1A18),
              )
            : theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
      ),
      actions: [
        if (count == 1)
          IconButton(
            icon: const Icon(Icons.more_vert),
            tooltip: "More Options",
            onPressed: () {
              final selectedId = state.selectedBookIds.first;
              final selectedBook = state.filteredBooks.firstWhere((b) => b.id == selectedId);
              controller.exitSelectionMode();
              BookItemActionHandler.showBookOptionsMenu(context, selectedBook, controller);
            },
          ),
        IconButton(
          icon: const Icon(Icons.bookmark_add_outlined),
          tooltip: "Add to Collection",
          onPressed: count > 0
              ? () {
                  showAddToCollectionDialog(
                    context,
                    bookIds: state.selectedBookIds,
                    onCompleted: controller.exitSelectionMode,
                  );
                }
              : null,
        ),
        IconButton(
          icon: Icon(state.isAllSelected ? Icons.deselect : Icons.select_all),
          tooltip: state.isAllSelected ? "Deselect All" : "Select All",
          onPressed: state.isAllSelected ? controller.deselectAll : controller.selectAll,
        ),
        IconButton(
          icon: Icon(
            Icons.delete_outline,
            color: count > 0 ? theme.colorScheme.error : null,
          ),
          tooltip: "Delete Selected",
          onPressed: count > 0 ? () => _confirmBatchDeleteBooks(context, state, controller) : null,
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Future<void> _importFilesAction(BuildContext context, LibraryController controller) async {
    final mode = await StorageModeDialog.show(
      context,
      targetType: StorageTargetType.books,
    );
    if (mode != null && context.mounted) {
      final result = await controller.pickAndImportFiles(mode: mode, openIfSingle: true);
      if (!context.mounted || result.isCancelled) return;

      if (result.singleBookToOpen != null) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => ReaderScreen(book: result.singleBookToOpen!)),
        ).then((_) {
          if (context.mounted) {
            controller.loadBooks();
            controller.generateCoverForBook(result.singleBookToOpen!.id);
          }
        });
      } else {
        final message = result.duplicateCount > 0
            ? 'Imported ${result.addedCount} books (${result.duplicateCount} already in library)'
            : 'Imported ${result.addedCount} books';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  Future<void> _confirmBatchDeleteBooks(
    BuildContext context,
    LibraryState state,
    LibraryController controller,
  ) async {
    final count = state.selectedCount;
    if (count == 0) return;

    final selectedBooks = state.books.where((b) => state.selectedBookIds.contains(b.id)).toList();
    final hasImportedBooks = selectedBooks.any((b) => b.sourceType == BookSourceType.imported && b.filePath.isNotEmpty);
    final hasLinkedBooks = selectedBooks.any((b) => b.sourceType == BookSourceType.linked && b.sourceUri != null && b.sourceUri!.isNotEmpty);

    bool deletePhysicalFiles = hasImportedBooks;

    final confirmed = await showAmbianceDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final ambiance = dialogCtx.ambiance;
        final isEInk = ambiance.isEInk;
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            return AmbianceDialogFrame(
              title: Row(
                children: [
                  Icon(
                    Icons.delete_outline,
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : Theme.of(dialogCtx).colorScheme.error,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Delete $count Books?')),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Are you sure you want to remove $count selected books from your library?',
                  ),
                  if (hasImportedBooks || hasLinkedBooks) ...[
                    const SizedBox(height: 16),
                    InkWell(
                      onTap: () => setDialogState(
                        () => deletePhysicalFiles = !deletePhysicalFiles,
                      ),
                      borderRadius: BorderRadius.circular(ambiance.radius.control),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4.0),
                        child: Row(
                          children: [
                            AmbianceSelectionCheckbox(
                              isSelected: deletePhysicalFiles,
                              ambianceOverride: ambiance,
                            ),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                'Also delete files from device',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                AmbianceActionButton(
                  label: 'Cancel',
                  compact: true,
                  onPressed: () => Navigator.of(dialogCtx).pop(false),
                ),
                AmbianceActionButton(
                  label: 'Delete',
                  icon: Icons.delete_outline,
                  isPrimary: true,
                  isDestructive: true,
                  compact: true,
                  onPressed: () => Navigator.of(dialogCtx).pop(true),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed == true && context.mounted) {
      await controller.deleteSelectedBooks(deletePhysicalFiles: deletePhysicalFiles);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Removed $count books from library'),
            action: SnackBarAction(
              label: 'Dismiss',
              onPressed: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(),
            ),
          ),
        );
      }
    }
  }
}

/// Instantaneous (0ms) inverting ledger option row for Kindle Carta sheets.
class _KindleSheetOptionRow extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool isSelected;
  final IconData? trailingIcon;
  final VoidCallback onTap;

  const _KindleSheetOptionRow({
    required this.icon,
    required this.label,
    required this.isSelected,
    this.trailingIcon,
    required this.onTap,
  });

  @override
  State<_KindleSheetOptionRow> createState() => _KindleSheetOptionRowState();
}

class _KindleSheetOptionRowState extends State<_KindleSheetOptionRow> {
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    final invert = _isPressed;
    final rowBg = invert
        ? const Color(0xFF1A1A18)
        : (widget.isSelected ? const Color(0xFFE0DCD3) : Colors.transparent);
    final fgColor = invert ? const Color(0xFFEAE6DF) : const Color(0xFF1A1A18);
    final iconBoxBg = invert ? const Color(0xFF1A1A18) : const Color(0xFFEAE6DF);
    final iconBoxBorder = invert ? const Color(0xFFEAE6DF) : const Color(0xFF1A1A18);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => setState(() => _isPressed = true),
      onPointerUp: (_) => setState(() => _isPressed = false),
      onPointerCancel: (_) => setState(() => _isPressed = false),
      child: InkWell(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: rowBg,
            border: Border(
              left: BorderSide(
                color: widget.isSelected ? const Color(0xFF1A1A18) : Colors.transparent,
                width: 4.0,
              ),
              bottom: const BorderSide(color: Color(0xFF9E9A90), width: 1.0),
            ),
          ),
          child: Row(
            children: [
              // Sharp 2px square ink frame behind icon
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: iconBoxBg,
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(color: iconBoxBorder, width: 1.0),
                ),
                child: Icon(widget.icon, size: 18, color: fgColor),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  widget.label,
                  style: GoogleFonts.robotoSlab(
                    fontSize: 14.5,
                    fontWeight: widget.isSelected ? FontWeight.w700 : FontWeight.w600,
                    color: fgColor,
                  ),
                ),
              ),
              if (widget.isSelected)
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: invert ? const Color(0xFFEAE6DF) : const Color(0xFF1A1A18),
                    borderRadius: BorderRadius.circular(2),
                    border: Border.all(
                      color: invert ? const Color(0xFFEAE6DF) : const Color(0xFF1A1A18),
                      width: 1.5,
                    ),
                  ),
                  child: Icon(
                    widget.trailingIcon ?? Icons.check,
                    size: 15,
                    color: invert ? const Color(0xFF1A1A18) : const Color(0xFFEAE6DF),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
