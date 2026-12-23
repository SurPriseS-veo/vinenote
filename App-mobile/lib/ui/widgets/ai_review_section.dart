import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/services/items_service.dart';
import '../../models/vine_item.dart';
import 'app_forms.dart';

/// Bloc « Avis rédigé par l'IA » d'une fiche article : file d'attente,
/// consigne ponctuelle facultative (repliable), état en direct et texte prêt à copier.
class AiReviewSection extends StatefulWidget {
  final VineItem item;
  final Future<VineItem> Function({bool? requested, String? prompt, String? aiReview})? onUpdate;
  final Future<VineItem> Function({String? prompt})? onGenerate;
  final Future<VineItem> Function()? onMarkPosted;

  /// Si vrai, la zone de consigne ponctuelle reste repliée tant qu'elle est vide.
  final bool collapsiblePrompt;

  /// Si vrai, une clé API Gemini est configurée côté serveur : génération directe en 1 clic.
  final bool directAiEnabled;

  const AiReviewSection({
    super.key,
    required this.item,
    this.onUpdate,
    this.onGenerate,
    this.onMarkPosted,
    this.collapsiblePrompt = false,
    this.directAiEnabled = false,
  });

  @override
  State<AiReviewSection> createState() => _AiReviewSectionState();
}

class _AiReviewSectionState extends State<AiReviewSection> {
  static const _violet = Color(0xFF8B5CF6);
  static const _emerald = Color(0xFF10B981);
  static const _amber = Color(0xFFF59E0B);
  static final DateFormat _stamp = DateFormat('dd/MM à HH:mm');

  late final TextEditingController _promptController = TextEditingController(text: widget.item.aiReviewPrompt);
  late bool _promptExpanded = !widget.collapsiblePrompt || widget.item.aiReviewPrompt.trim().isNotEmpty;
  bool _busy = false;
  bool _generating = false;
  bool _copied = false;

  @override
  void didUpdateWidget(covariant AiReviewSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        (oldWidget.item.aiReviewPrompt != widget.item.aiReviewPrompt &&
            _promptController.text == oldWidget.item.aiReviewPrompt)) {
      _promptController.text = widget.item.aiReviewPrompt;
      _promptExpanded = !widget.collapsiblePrompt || widget.item.aiReviewPrompt.trim().isNotEmpty;
      _copied = false;
    }
  }

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _send({bool? requested, String? prompt, String? aiReview, String? successMessage}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final update = widget.onUpdate;
      if (update != null) {
        await update(requested: requested, prompt: prompt, aiReview: aiReview);
      } else {
        await ItemsService().updateAiReview(
          asin: widget.item.asin,
          requested: requested,
          prompt: prompt,
          aiReview: aiReview,
        );
      }
      if (mounted && successMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(successMessage),
          backgroundColor: _emerald,
          duration: const Duration(seconds: 2),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(describeError(error)),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _generateDirect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _generating = true;
    });
    try {
      final generate = widget.onGenerate;
      if (generate != null) {
        await generate(prompt: _promptController.text);
      } else {
        await ItemsService().generateAiReview(
          asin: widget.item.asin,
          prompt: _promptController.text,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Avis généré par Gemini !'),
          backgroundColor: _emerald,
          duration: Duration(seconds: 2),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(describeError(error)),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _generating = false;
        });
      }
    }
  }

  Future<void> _copyAiReview() async {
    final text = widget.item.aiReview.trim();
    if (text.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      setState(() => _copied = true);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Avis IA copié dans le presse-papier !'),
        backgroundColor: _emerald,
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

  Future<void> _markPosted() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final mark = widget.onMarkPosted;
      if (mark != null) {
        await mark();
      } else {
        await ItemsService().updateItemStatus(widget.item.asin, VineStatus.reviewed);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Article marqué comme posté (Avis rédigé).'),
          backgroundColor: _emerald,
          duration: Duration(seconds: 2),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(describeError(error)),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _buildPromptArea() {
    if (widget.collapsiblePrompt && !_promptExpanded) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => _promptExpanded = true),
          icon: const Icon(Icons.add_rounded, size: 15),
          label: const Text('Ajouter une consigne ponctuelle (facultatif)'),
          style: TextButton.styleFrom(
            foregroundColor: Colors.white60,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(fontSize: 12),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.collapsiblePrompt)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: TextButton.icon(
              onPressed: () => setState(() => _promptExpanded = false),
              icon: const Icon(Icons.remove_rounded, size: 15),
              label: const Text('Masquer la consigne ponctuelle'),
              style: TextButton.styleFrom(
                foregroundColor: Colors.white54,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        TextField(
          controller: _promptController,
          maxLines: 2,
          maxLength: 2000,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Consigne ponctuelle pour cet article (facultatif)',
            labelStyle: TextStyle(color: Colors.white60, fontSize: 12),
            hintText: 'Ex : Fais court (5 lignes), précise que ça taille petit...',
            hintStyle: TextStyle(color: Colors.white30, fontSize: 12),
            counterText: '',
            filled: true,
            fillColor: Color(0xFF0F172A),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(8)),
              borderSide: BorderSide(color: Color(0xFF334155)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(8)),
              borderSide: BorderSide(color: Color(0xFF334155)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(8)),
              borderSide: BorderSide(color: _violet),
            ),
          ),
          onChanged: (_) => setState(() {}),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final pending = item.hasAiReviewRequest;
    final ready = item.hasAiReview;
    final alreadyPosted = item.status == VineStatus.reviewed || item.status == VineStatus.validated;
    final promptChanged = _promptController.text != item.aiReviewPrompt;
    final borderColor = pending
        ? _amber.withValues(alpha: 0.55)
        : ready
        ? _violet.withValues(alpha: 0.55)
        : const Color(0xFF334155);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome_rounded, color: _violet, size: 18),
                  SizedBox(width: 7),
                  Text(
                    'Avis rédigé par l’IA',
                    style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              if (pending)
                _statusPill(
                  color: _amber,
                  icon: Icons.schedule_rounded,
                  label: 'En attente de l’IA',
                )
              else if (ready) ...[
                _statusPill(
                  color: _emerald,
                  icon: Icons.check_circle_outline_rounded,
                  label: item.aiReviewUpdatedAt == null
                      ? 'Avis IA prêt'
                      : 'Avis IA prêt · ${_stamp.format(item.aiReviewUpdatedAt!)}',
                ),
                if (alreadyPosted)
                  _statusPill(
                    color: const Color(0xFF38BDF8),
                    icon: Icons.task_alt_rounded,
                    label: item.status == VineStatus.validated ? 'Avis validé' : 'Avis posté',
                  ),
              ],
            ],
          ),

          // Quand l'avis IA est prêt, le texte et les actions de publication viennent en premier.
          if (ready) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    item.aiReview,
                    style: const TextStyle(color: Colors.white, fontSize: 13.5, height: 1.45),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${item.aiReview.trim().length} caractères',
                    style: TextStyle(
                      fontSize: 11,
                      color: item.aiReview.trim().length >= 500 ? _emerald : Colors.white54,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _copyAiReview,
                  icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 17),
                  label: Text(_copied ? 'Copié !' : 'Copier l’avis IA'),
                  style: FilledButton.styleFrom(
                    backgroundColor: _copied ? const Color(0xFF059669) : _emerald,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                if (!alreadyPosted)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _markPosted,
                    icon: const Icon(Icons.task_alt_rounded, size: 17),
                    label: const Text('Marquer comme posté'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF34D399),
                      side: const BorderSide(color: _emerald),
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                if (widget.directAiEnabled)
                  TextButton.icon(
                    onPressed: _busy ? null : _generateDirect,
                    icon: _generating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: _violet),
                          )
                        : const Icon(Icons.bolt_rounded, size: 16),
                    label: Text(_generating ? 'Génération…' : 'Régénérer (Gemini)'),
                    style: TextButton.styleFrom(foregroundColor: const Color(0xFFA78BFA)),
                  )
                else if (!pending)
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _send(
                              requested: true,
                              prompt: _promptController.text,
                              successMessage: 'Demande d’avis IA ajoutée à la file.',
                            ),
                    icon: _busy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: _violet),
                          )
                        : const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: const Text('Redemander à l’IA'),
                    style: TextButton.styleFrom(foregroundColor: const Color(0xFFA78BFA)),
                  ),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _send(
                            aiReview: '',
                            successMessage: 'Avis IA effacé.',
                          ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Effacer'),
                  style: TextButton.styleFrom(foregroundColor: Colors.white54),
                ),
              ],
            ),
            if (pending) ...[
              const SizedBox(height: 10),
              _buildPendingActions(promptChanged),
            ],
            const SizedBox(height: 10),
            _buildPromptArea(),
          ] else ...[
            if (pending) ...[
              const SizedBox(height: 8),
              const Text(
                'Demande en file d’attente : l’avis apparaîtra ici au prochain passage de votre agent IA.',
                style: TextStyle(color: Colors.white60, fontSize: 12, height: 1.35),
              ),
            ],
            const SizedBox(height: 10),
            _buildPromptArea(),
            const SizedBox(height: 10),
            if (widget.directAiEnabled)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _generateDirect,
                    icon: _generating
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.bolt_rounded, size: 17),
                    label: Text(
                      _generating
                          ? 'Génération…'
                          : pending
                          ? 'Générer maintenant (Gemini)'
                          : 'Générer l’avis (Gemini)',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: _violet,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                  if (pending) _buildPendingActions(promptChanged),
                ],
              )
            else if (!pending)
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _send(
                          requested: true,
                          prompt: _promptController.text,
                          successMessage: 'Demande d’avis IA ajoutée à la file.',
                        ),
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.auto_awesome_rounded, size: 17),
                label: const Text('Demander l’avis à l’IA'),
                style: FilledButton.styleFrom(
                  backgroundColor: _violet,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              )
            else
              _buildPendingActions(promptChanged),
          ],
        ],
      ),
    );
  }

  Widget _buildPendingActions(bool promptChanged) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _send(
                    requested: false,
                    successMessage: 'Demande d’avis IA annulée.',
                  ),
          icon: const Icon(Icons.close_rounded, size: 17),
          label: const Text('Annuler la demande'),
          style: OutlinedButton.styleFrom(
            foregroundColor: _amber,
            side: BorderSide(color: _amber.withValues(alpha: 0.7)),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
        if (promptChanged)
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _send(
                      prompt: _promptController.text,
                      successMessage: 'Consigne mise à jour.',
                    ),
            icon: const Icon(Icons.save_outlined, size: 17),
            label: const Text('Enregistrer la consigne'),
            style: FilledButton.styleFrom(
              backgroundColor: _violet,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
      ],
    );
  }

  Widget _statusPill({required Color color, required IconData icon, required String label}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
