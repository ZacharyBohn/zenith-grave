import 'package:flutter/material.dart';

import '../spec/world_option.dart';
import '../world/world_info.dart';
import '../world/world_save.dart';

/// The worlds under [saves], the last played first: a card each (its name, its
/// mode, its seed, how long it has been played and when last), Play, inline
/// Rename, a slide-in red Delete confirmation on the card itself (not clickable
/// until fully slid in, soft-deleting to a recoverable 3-day Deleted Worlds
/// list), and New world. Every change goes through [saves].
class WorldList extends StatefulWidget {
  /// The worlds of [saves]; [onPlay] takes the slot to play, [onBack] leaves.
  const WorldList({
    super.key,
    required this.saves,
    required this.onPlay,
    required this.onBack,
    this.modes = true,
    this.options = const [],
  });

  /// Where the worlds are.
  final WorldSaves saves;

  /// Whether a new world picks its `WorldMode`.
  final bool modes;

  /// The game's own choices a new world picks (`TitleSpec.worldOptions`);
  /// [WorldOption.check]ed as the list is built.
  final List<WorldOption> options;

  /// Plays the world in this slot.
  final ValueChanged<String> onPlay;

  /// Back to the menu.
  final VoidCallback onBack;

  /// Duration of the slide-in red Delete confirmation animation.
  static const Duration deleteSlideDuration = Duration(milliseconds: 280);

  /// How long a world has been played: `45 s`, `12 min`, `3 h 05 min`.
  static String playTimeLabel(Duration d) {
    if (d.inMinutes < 1) return '${d.inSeconds} s';
    if (d.inHours < 1) return '${d.inMinutes} min';
    return '${d.inHours} h ${(d.inMinutes % 60).toString().padLeft(2, '0')} min';
  }

  /// When, to the minute: `2026-10-02 14:03`.
  static String dateLabel(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  /// Remaining time before a soft-deleted world is auto-purged.
  static String remainingTrashLabel(DateTime deletedAt, DateTime now) {
    final remaining = WorldSaves.trashRetention - now.difference(deletedAt);
    if (remaining <= Duration.zero) return 'Auto-deletes soon';
    if (remaining.inDays >= 1) {
      final hrs = remaining.inHours % 24;
      return hrs > 0 ? 'Auto-deletes in ${remaining.inDays}d ${hrs}h' : 'Auto-deletes in ${remaining.inDays}d';
    }
    if (remaining.inHours >= 1) {
      final mins = remaining.inMinutes % 60;
      return mins > 0 ? 'Auto-deletes in ${remaining.inHours}h ${mins}m' : 'Auto-deletes in ${remaining.inHours}h';
    }
    return 'Auto-deletes in < 1h';
  }

  /// The line under a world's name: its mode, what it chose of [options]
  /// (a world made before an option was offered has nothing of it), its
  /// seed, its play time.
  static String detailsOf(WorldInfo w, [List<WorldOption> options = const []]) => [
    if (w.mode case final m?)
      switch (m) {
        WorldMode.survival => 'Survival',
        WorldMode.creative => 'Creative',
      },
    for (final o in options) ?o.choices[w.options[o.id]],
    'seed ${w.seed}',
    if (w.lastPlayed case final at?) ...['played ${playTimeLabel(w.playTime)}', 'last ${dateLabel(at)}'] else 'new',
  ].join(' · ');

  @override
  State<WorldList> createState() => _WorldListState();
}

enum _InlineAction { none, rename }

class _WorldListState extends State<WorldList> with SingleTickerProviderStateMixin {
  late List<WorldInfo> _worlds = widget.saves.worlds();
  late List<WorldInfo> _deletedWorlds = widget.saves.deletedWorlds();
  String? _selected;
  bool _making = false;
  bool _viewingDeleted = false;
  _InlineAction _inline = _InlineAction.none;

  String? _armedDeleteSlot;
  bool _deleteConfirmReady = false;
  late final AnimationController _deleteSlide = AnimationController(
    vsync: this,
    duration: WorldList.deleteSlideDuration,
  );
  late final Animation<double> _deleteCurve = CurvedAnimation(
    parent: _deleteSlide,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  final TextEditingController _name = TextEditingController(text: 'New world');
  final TextEditingController _seed = TextEditingController();
  final TextEditingController _renameController = TextEditingController();
  final FocusNode _renameButtonFocus = FocusNode();
  WorldMode _mode = WorldMode.survival;
  late final Map<String, String> _options = {for (final o in widget.options) o.id: o.first};

  @override
  void initState() {
    super.initState();
    WorldOption.check(widget.options);
    _selected = _worlds.firstOrNull?.slot;
    _deleteSlide.addStatusListener(_onDeleteSlideStatus);
  }

  void _onDeleteSlideStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed) {
      if (!_deleteConfirmReady) setState(() => _deleteConfirmReady = true);
    } else if (status == AnimationStatus.dismissed) {
      if (_armedDeleteSlot != null || _deleteConfirmReady) {
        setState(() {
          _armedDeleteSlot = null;
          _deleteConfirmReady = false;
        });
      }
    } else if (_deleteConfirmReady) {
      setState(() => _deleteConfirmReady = false);
    }
  }

  @override
  void dispose() {
    _deleteSlide.removeStatusListener(_onDeleteSlideStatus);
    _deleteSlide.dispose();
    _name.dispose();
    _seed.dispose();
    _renameController.dispose();
    _renameButtonFocus.dispose();
    super.dispose();
  }

  WorldInfo? get _selection => _worlds.where((w) => w.slot == _selected).firstOrNull;

  void _refresh(String? select) {
    _deleteSlide.stop();
    _deleteSlide.value = 0.0;
    setState(() {
      _worlds = widget.saves.worlds();
      _deletedWorlds = widget.saves.deletedWorlds();
      _selected = select ?? _worlds.firstOrNull?.slot;
      _inline = _InlineAction.none;
      _armedDeleteSlot = null;
      _deleteConfirmReady = false;
      if (_viewingDeleted && _deletedWorlds.isEmpty) {
        _viewingDeleted = false;
      }
    });
  }

  void _create() {
    final w = widget.saves.create(
      _name.text,
      seed: WorldSaves.seedOf(_seed.text),
      mode: widget.modes ? _mode : null,
      options: _options,
    );
    widget.onPlay(w.slot);
  }

  void _startRename(WorldInfo w) {
    _disarmDeleteImmediate();
    _renameController.text = w.name;
    setState(() => _inline = _InlineAction.rename);
  }

  void _commitRename(WorldInfo w) {
    final next = _renameController.text.trim();
    if (next.isEmpty) return;
    widget.saves.rename(w.slot, next);
    _refresh(w.slot);
  }

  void _armDelete(String slot) {
    setState(() {
      if (!_viewingDeleted) _selected = slot;
      _inline = _InlineAction.none;
      _armedDeleteSlot = slot;
      _deleteConfirmReady = false;
    });
    _deleteSlide.forward(from: 0.0);
  }

  void _disarmDelete() {
    if (_armedDeleteSlot == null) return;
    setState(() => _deleteConfirmReady = false);
    _deleteSlide.reverse();
  }

  void _disarmDeleteImmediate() {
    if (_armedDeleteSlot == null && !_deleteConfirmReady) return;
    _deleteSlide.stop();
    _deleteSlide.value = 0.0;
    _armedDeleteSlot = null;
    _deleteConfirmReady = false;
  }

  void _commitSoftDelete(WorldInfo w) {
    if (!_deleteConfirmReady || _armedDeleteSlot != w.slot) return;
    widget.saves.softDelete(w.slot);
    _refresh(null);
  }

  void _commitPermanentDelete(WorldInfo w) {
    if (!_deleteConfirmReady || _armedDeleteSlot != w.slot) return;
    widget.saves.delete(w.slot);
    _refresh(_selected);
  }

  void _restoreDeleted(WorldInfo w) {
    widget.saves.restoreWorld(w.slot);
    _refresh(w.slot);
    if (_deletedWorlds.isEmpty) {
      setState(() => _viewingDeleted = false);
    }
  }

  void _cancelInline() {
    final wasRename = _inline == _InlineAction.rename;
    setState(() => _inline = _InlineAction.none);
    if (wasRename) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _renameButtonFocus.requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_making) {
      return Actions(
        actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => setState(() => _making = false))},
        child: _form(),
      );
    }
    if (_inline != _InlineAction.none) {
      return Actions(
        actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => _cancelInline())},
        child: _list(),
      );
    }
    if (_armedDeleteSlot != null) {
      return Actions(
        actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => _disarmDelete())},
        child: _viewingDeleted ? _deletedList() : _list(),
      );
    }
    return _viewingDeleted ? _deletedList() : _list();
  }

  ButtonStyle _secondaryButtonStyle() => OutlinedButton.styleFrom(
    foregroundColor: Colors.white,
    backgroundColor: const Color(0x16FFFFFF),
    side: const BorderSide(color: Color(0x28FFFFFF)),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );

  /// The red confirmation button that slides in from the right edge of a world
  /// card and stays non-clickable until the animation fully completes.
  Widget _slideInConfirmButton({
    required Key buttonKey,
    required String label,
    required VoidCallback onConfirm,
  }) {
    return AnimatedBuilder(
      animation: _deleteCurve,
      builder: (context, child) {
        final t = _deleteCurve.value;
        return ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: t.clamp(0.0, 1.0),
            child: FractionalTranslation(
              translation: Offset(1.0 - t, 0.0),
              child: child,
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Cancel',
              visualDensity: VisualDensity.compact,
              onPressed: _disarmDelete,
              icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xCCFFFFFF)),
            ),
            IgnorePointer(
              ignoring: !_deleteConfirmReady,
              child: FilledButton(
                key: buttonKey,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  disabledBackgroundColor: const Color(0x99DC2626),
                  foregroundColor: Colors.white,
                  disabledForegroundColor: const Color(0xBBFFFFFF),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: _deleteConfirmReady ? onConfirm : null,
                child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list() {
    final sel = _selection;
    final secondaryStyle = _secondaryButtonStyle();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: _worlds.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32, horizontal: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.public_off_rounded, size: 36, color: Color(0x66FFFFFF)),
                      SizedBox(height: 10),
                      Text('No worlds yet.', textAlign: TextAlign.center, style: TextStyle(color: Color(0xB8FFFFFF))),
                    ],
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: _worlds.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final w = _worlds[index];
                    final selected = w.slot == _selected;
                    final isCreative = w.mode == WorldMode.creative;
                    final isArmed = _armedDeleteSlot == w.slot;
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          if (_armedDeleteSlot != null) _disarmDelete();
                          setState(() {
                            _selected = w.slot;
                            _inline = _InlineAction.none;
                          });
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: isArmed
                                ? const Color(0x22EF4444)
                                : (selected ? const Color(0x2638A169) : const Color(0x12FFFFFF)),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isArmed
                                  ? const Color(0x88EF4444)
                                  : (selected ? const Color(0xAA38A169) : const Color(0x1AFFFFFF)),
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: selected ? const Color(0x3838A169) : const Color(0x1AFFFFFF),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  isCreative ? Icons.auto_awesome_rounded : Icons.terrain_rounded,
                                  size: 18,
                                  color: selected ? const Color(0xFF6EE7B7) : const Color(0xBBFFFFFF),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      w.name,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      WorldList.detailsOf(w, widget.options),
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12, color: Color(0xAAFFFFFF)),
                                    ),
                                  ],
                                ),
                              ),
                              if (isArmed)
                                _slideInConfirmButton(
                                  buttonKey: ValueKey('confirm_delete_${w.slot}'),
                                  label: 'Delete',
                                  onConfirm: () => _commitSoftDelete(w),
                                )
                              else
                                IconButton(
                                  key: ValueKey('arm_delete_${w.slot}'),
                                  tooltip: 'Delete ${w.name}',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _armDelete(w.slot),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 19,
                                    color: Color(0xAAFCA5A5),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (sel != null && _inline == _InlineAction.rename) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0x1FFFFFFF),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _renameController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'New name',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _commitRename(sel),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF38A169),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _renameController.text.trim().isEmpty ? null : () => _commitRename(sel),
                  child: const Text('Rename'),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  style: secondaryStyle,
                  onPressed: _cancelInline,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              autofocus: sel != null,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF38A169),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: sel == null ? null : () => widget.onPlay(sel.slot),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: const Text('Play'),
            ),
            OutlinedButton.icon(
              autofocus: sel == null,
              style: secondaryStyle,
              onPressed: () {
                _disarmDeleteImmediate();
                setState(() {
                  _inline = _InlineAction.none;
                  _making = true;
                });
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New world'),
            ),
            OutlinedButton(
              focusNode: _renameButtonFocus,
              style: secondaryStyle,
              onPressed: sel == null ? null : () => _startRename(sel),
              child: const Text('Rename'),
            ),
            OutlinedButton(
              style: secondaryStyle.copyWith(
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.disabled) ? null : const Color(0xFFFCA5A5),
                ),
              ),
              onPressed: sel == null ? null : () => _armDelete(sel.slot),
              child: const Text('Delete'),
            ),
            if (_deletedWorlds.isNotEmpty)
              OutlinedButton.icon(
                style: secondaryStyle.copyWith(
                  foregroundColor: const WidgetStatePropertyAll(Color(0xFFFDE68A)),
                ),
                onPressed: () {
                  _disarmDeleteImmediate();
                  setState(() {
                    _inline = _InlineAction.none;
                    _deletedWorlds = widget.saves.deletedWorlds();
                    _viewingDeleted = true;
                  });
                },
                icon: const Icon(Icons.restore_from_trash_rounded, size: 17),
                label: Text('Deleted (${_deletedWorlds.length})'),
              ),
            OutlinedButton(
              style: secondaryStyle,
              onPressed: widget.onBack,
              child: const Text('Back'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _deletedList() {
    final secondaryStyle = _secondaryButtonStyle();
    final now = widget.saves.clock();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0x1CF59E0B),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x44F59E0B)),
          ),
          child: const Row(
            children: [
              Icon(Icons.restore_from_trash_rounded, size: 17, color: Color(0xFFFDE68A)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Deleted worlds can be restored and are permanently removed after 3 days.',
                  style: TextStyle(fontSize: 12, color: Color(0xFFFEF3C7)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Flexible(
          child: _deletedWorlds.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                  child: Text(
                    'No deleted worlds.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xB8FFFFFF)),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: _deletedWorlds.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final w = _deletedWorlds[index];
                    final isArmed = _armedDeleteSlot == w.slot;
                    final expiry = WorldList.remainingTrashLabel(w.deletedAt!, now);
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          if (_armedDeleteSlot != null) _disarmDelete();
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: isArmed ? const Color(0x22EF4444) : const Color(0x12FFFFFF),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isArmed ? const Color(0x88EF4444) : const Color(0x1AFFFFFF),
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: const Color(0x1AF59E0B),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(
                                  Icons.delete_sweep_rounded,
                                  size: 18,
                                  color: Color(0xFFFDE68A),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      w.name,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '$expiry · ${WorldList.detailsOf(w, widget.options)}',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12, color: Color(0xAAFFFFFF)),
                                    ),
                                  ],
                                ),
                              ),
                              if (isArmed)
                                _slideInConfirmButton(
                                  buttonKey: ValueKey('confirm_purge_${w.slot}'),
                                  label: 'Delete forever',
                                  onConfirm: () => _commitPermanentDelete(w),
                                )
                              else ...[
                                FilledButton.icon(
                                  key: ValueKey('restore_${w.slot}'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: const Color(0xFF38A169),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  onPressed: () => _restoreDeleted(w),
                                  icon: const Icon(Icons.restore_rounded, size: 16),
                                  label: const Text('Restore'),
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  key: ValueKey('arm_purge_${w.slot}'),
                                  tooltip: 'Delete forever',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _armDelete(w.slot),
                                  icon: const Icon(
                                    Icons.delete_forever_rounded,
                                    size: 19,
                                    color: Color(0xAAFCA5A5),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            OutlinedButton.icon(
              style: secondaryStyle,
              onPressed: () {
                _disarmDeleteImmediate();
                setState(() => _viewingDeleted = false);
              },
              icon: const Icon(Icons.arrow_back_rounded, size: 17),
              label: const Text('Back to worlds'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _form() {
    final inputDeco = (String label, {String? hint}) => InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: const Color(0x16FFFFFF),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0x28FFFFFF)),
      ),
    );
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            decoration: inputDeco('Name'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _seed,
            decoration: inputDeco('Seed', hint: 'a number or any text; empty for a random one'),
          ),
          if (widget.modes) ...[
            const SizedBox(height: 12),
            SegmentedButton<WorldMode>(
              segments: const [
                ButtonSegment(value: WorldMode.survival, label: Text('Survival')),
                ButtonSegment(value: WorldMode.creative, label: Text('Creative')),
              ],
              selected: {_mode},
              onSelectionChanged: (s) => setState(() => _mode = s.single),
            ),
          ],
          for (final o in widget.options) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _options[o.id],
              decoration: inputDeco(o.label),
              items: [for (final c in o.choices.entries) DropdownMenuItem(value: c.key, child: Text(c.value))],
              onChanged: (v) => setState(() => _options[o.id] = v!),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF38A169),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _name.text.trim().isEmpty ? null : _create,
                child: const Text('Create'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0x28FFFFFF)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => setState(() => _making = false),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
