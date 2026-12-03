import 'dart:async';
import '../../core/services/photo_download.dart';
import '../../core/services/review_autosaver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/vine_item.dart';

class ReviewEditor extends StatefulWidget {
  final VineItem item;
  final Future<void> Function(String review, int rating, List<String> pros, List<String> cons) onSave;
  final Function(VineStatus newStatus)? onStatusChanged;
  final Future<int> Function(VineItem item, {void Function(int current, int total)? onProgress}) downloadPhotos;
  final bool showPhotoDownload;

  const ReviewEditor({
    super.key,
    required this.item,
    required this.onSave,
    this.onStatusChanged,
    this.downloadPhotos = downloadItemPhotos,
    this.showPhotoDownload = true,
  });

  @override
  State<ReviewEditor> createState() => _ReviewEditorState();
}

class _ReviewEditorState extends State<ReviewEditor> with WidgetsBindingObserver {
  late TextEditingController _reviewController;
  late TextEditingController _proController;
  late TextEditingController _conController;
  late int _rating;
  late List<String> _pros;
  late List<String> _cons;
  bool _copied = false;
  bool _downloadingPhotos = false;
  int _photoProgress = 0;
  late ReviewAutosaver _autosaver;
  ScaffoldMessengerState? _messenger;
  bool _saving = false;
  bool _saveFailed = false;
  bool _disposing = false;

  ReviewDraft get _draft => ReviewDraft(_reviewController.text, _rating, _pros, _cons);
  void _createAutosaver() {
    final callback = widget.onSave;
    _autosaver = ReviewAutosaver(initial: _draft,
      save: (draft) => callback(draft.text, draft.rating, draft.pros, draft.cons),
      onState: (saving) { if (mounted && !_disposing) setState(() => _saving = saving); },
      onError: (_) {
        if (mounted && !_disposing) setState(() => _saveFailed = true);
        if (_messenger?.mounted ?? false) {
          _messenger!.showSnackBar(const SnackBar(
          content: Text('Avis non enregistré. Réessayez avant de quitter la fiche.'),
          backgroundColor: Colors.redAccent));
        }
      });
  }
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reviewController = TextEditingController(text: widget.item.reviewDraft);
    _proController = TextEditingController();
    _conController = TextEditingController();
    _rating = widget.item.rating;
    _pros = List.from(widget.item.pros);
    _cons = List.from(widget.item.cons);
    _createAutosaver();
  }

  @override
  void didUpdateWidget(covariant ReviewEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      unawaited(_autosaver.close());
      _reviewController.text = widget.item.reviewDraft;
      _rating = widget.item.rating;
      _pros = List.from(widget.item.pros);
      _cons = List.from(widget.item.cons);
      _copied = false;
      _createAutosaver();
    }
  }

  @override
  void dispose() {
    _disposing = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_autosaver.close());
    _reviewController.dispose();
    _proController.dispose();
    _conController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_autosaver.flush());
  }

  /// Certains titres Amazon arrivent collés deux fois (« AB » → « ABAB ») :
  /// on n'en copie qu'un exemplaire.
  static String _cleanTitle(String raw) {
    final title = raw.trim();
    if (title.length.isEven && title.length >= 2) {
      final half = title.length ~/ 2;
      if (title.substring(0, half) == title.substring(half)) {
        return title.substring(0, half).trim();
      }
    }
    return title;
  }

  /// Un seul texte avec tout ce qu'il faut pour publier l'avis.
  String _buildCopyText() {
    final review = _reviewController.text.trim();
    final lines = <String>[
      'Titre : ${_cleanTitle(widget.item.title)}',
      'Note : ${_rating > 0 ? '$_rating/5' : 'non noté'}',
      '',
      'Avis :',
      review.isEmpty ? '—' : review,
      '',
      'Points forts :',
      if (_pros.isEmpty) '—' else ..._pros.map((point) => '• ${point.trim()}'),
      '',
      'Points faibles :',
      if (_cons.isEmpty) '—' else ..._cons.map((point) => '• ${point.trim()}'),
    ];
    return lines.join('\n');
  }

  Future<void> _copyAll() async {
    try {
      await Clipboard.setData(ClipboardData(text: _buildCopyText()));
      if (!mounted) return;
      setState(() => _copied = true);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Avis et infos copiés dans le presse-papier !'),
        backgroundColor: Color(0xFF10B981),
        duration: Duration(seconds: 2),
      ));
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Copie impossible. Réessayez.'),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
  }

  Future<void> _downloadPhotos() async {
    if (_downloadingPhotos || widget.item.photoIds.isEmpty) return;
    setState(() {
      _downloadingPhotos = true;
      _photoProgress = 0;
    });
    try {
      final count = await widget.downloadPhotos(
        widget.item,
        onProgress: (current, total) {
          if (mounted) setState(() => _photoProgress = current);
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ouverture de $count téléchargement(s) demandée.'),
          backgroundColor: const Color(0xFF10B981),
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Téléchargement des photos impossible. Réessayez.'),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) setState(() => _downloadingPhotos = false);
    }
  }

  void _addPro() {
    final text = _proController.text.trim();
    if (text.isNotEmpty && text.length <= 500 && _pros.length < 20) {
      setState(() {
        _pros.add(text);
        _proController.clear();
      });
      _saveDraft();
    }
  }

  void _addCon() {
    final text = _conController.text.trim();
    if (text.isNotEmpty && text.length <= 500 && _cons.length < 20) {
      setState(() {
        _cons.add(text);
        _conController.clear();
      });
      _saveDraft();
    }
  }

  void _saveDraft() {
    _saveFailed = false;
    _autosaver.update(_draft);
  }

  @override
  Widget build(BuildContext context) {
    final charCount = _reviewController.text.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Text(_saveFailed ? 'Échec de sauvegarde' : _saving ? 'Enregistrement...' : 'Sauvegarde automatique',
            style: TextStyle(fontSize: 11, color: _saveFailed ? Colors.redAccent : Colors.white54)),
          if (_saveFailed) TextButton(onPressed: () { setState(() => _saveFailed = false); _autosaver.flush(); }, child: const Text('Réessayer')),
        ]),
        // En-tête avec note par étoiles et actions de copie
        Wrap(
          spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // Note par étoiles
            Wrap(
              spacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(5, (index) {
                    final starIndex = index + 1;
                    final isFilled = _rating > 0 && starIndex <= _rating;
                    return IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      tooltip: "$starIndex étoile${starIndex > 1 ? 's' : ''}",
                      icon: Icon(
                        isFilled ? Icons.star_rounded : Icons.star_outline_rounded,
                        color: isFilled ? Colors.amber : Colors.white24,
                        size: 28,
                      ),
                      onPressed: () {
                        // Cliquer sur la même étoile permet de désélectionner (retour à 0)
                        setState(() => _rating = (_rating == starIndex) ? 0 : starIndex);
                        _saveDraft();
                      },
                    );
                  }),
                ),
                const SizedBox(width: 8),
                Text(
                  _rating > 0 ? "$_rating/5" : "Non noté",
                  style: TextStyle(
                    color: _rating > 0 ? Colors.amber : Colors.white38,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),

            // Un seul bouton : titre, note, avis, points forts et faibles
            FilledButton.icon(
              onPressed: _copyAll,
              icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
              label: Text(_copied ? 'Copié !' : 'Tout copier'),
              style: FilledButton.styleFrom(
                backgroundColor: _copied ? const Color(0xFF059669) : const Color(0xFF10B981),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            // Les photos du test, prêtes à joindre à l'avis Amazon
            if (widget.showPhotoDownload && widget.item.photoIds.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _downloadingPhotos ? null : _downloadPhotos,
                icon: _downloadingPhotos
                    ? const SizedBox(width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF34D399)))
                    : const Icon(Icons.download_rounded, size: 18),
                label: Text(_downloadingPhotos
                    ? 'Envoi ($_photoProgress/${widget.item.photoIds.length})…'
                    : 'Télécharger les photos (${widget.item.photoIds.length})'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF34D399),
                  side: const BorderSide(color: Color(0xFF10B981)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),

        // Zone de texte de l'avis
        Container(
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: Column(
            children: [
              TextField(
                controller: _reviewController,
                maxLines: 7,
                maxLength: 20000,
                style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.4),
                decoration: const InputDecoration(
                  hintText: 'Rédigez votre avis Vine ici (critères de test, ressenti, qualité des finitions)...',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 13),
                  contentPadding: EdgeInsets.all(14),
                  border: InputBorder.none,
                ),
                onChanged: (_) {
                  setState(() {});
                  _saveDraft();
                },
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: Color(0xFF334155))),
                ),
                child: Wrap(
                  spacing: 12, runSpacing: 4,
                  children: [
                    Text(
                      '$charCount caractères',
                      style: TextStyle(
                        fontSize: 12,
                        color: charCount >= 500 ? const Color(0xFF10B981) : Colors.white38,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (charCount < 500)
                      const Text(
                        'Recommandé : 500 caractères minimum',
                        style: TextStyle(fontSize: 11, color: Colors.amber),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Points forts & Points faibles (2 colonnes ou fluide)
        LayoutBuilder(
          builder: (context, constraints) {
            final isNarrow = constraints.maxWidth < 500;
            return isNarrow
                ? Column(
                    children: [
                      _buildProsSection(),
                      const SizedBox(height: 12),
                      _buildConsSection(),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildProsSection()),
                      const SizedBox(width: 12),
                      Expanded(child: _buildConsSection()),
                    ],
                  );
          },
        ),
      ],
    );
  }

  Widget _buildProsSection() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.add_circle_outline_rounded, color: Color(0xFF10B981), size: 18),
              SizedBox(width: 6),
              Text(
                'Points forts',
                style: TextStyle(color: Color(0xFF10B981), fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _proController,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  decoration: const InputDecoration(
                    hintText: 'Ex: Silencieux, finitions...',
                    hintStyle: TextStyle(color: Colors.white30, fontSize: 12),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    filled: true,
                    fillColor: Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(6)),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _addPro(),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filled(
                onPressed: _addPro,
                icon: const Icon(Icons.add_rounded, size: 16),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  minimumSize: const Size(32, 32),
                  padding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _pros.map((pro) {
              return Chip(
                label: Text(pro, style: const TextStyle(fontSize: 11, color: Colors.white)),
                backgroundColor: const Color(0xFF0F172A),
                side: const BorderSide(color: Color(0xFF10B981), width: 0.5),
                deleteIcon: const Icon(Icons.close_rounded, size: 14, color: Colors.white60),
                onDeleted: () {
                  setState(() => _pros.remove(pro));
                  _saveDraft();
                },
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildConsSection() {
    const roseColor = Color(0xFFF43F5E);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.remove_circle_outline_rounded, color: roseColor, size: 18),
              SizedBox(width: 6),
              Text(
                'Points faibles',
                style: TextStyle(color: roseColor, fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _conController,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  decoration: const InputDecoration(
                    hintText: 'Ex: Câble court, notice...',
                    hintStyle: TextStyle(color: Colors.white30, fontSize: 12),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    filled: true,
                    fillColor: Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(6)),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _addCon(),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filled(
                onPressed: _addCon,
                icon: const Icon(Icons.add_rounded, size: 16),
                style: IconButton.styleFrom(
                  backgroundColor: roseColor,
                  minimumSize: const Size(32, 32),
                  padding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _cons.map((con) {
              return Chip(
                label: Text(con, style: const TextStyle(fontSize: 11, color: Colors.white)),
                backgroundColor: const Color(0xFF0F172A),
                side: const BorderSide(color: roseColor, width: 0.5),
                deleteIcon: const Icon(Icons.close_rounded, size: 14, color: Colors.white60),
                onDeleted: () {
                  setState(() => _cons.remove(con));
                  _saveDraft();
                },
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
