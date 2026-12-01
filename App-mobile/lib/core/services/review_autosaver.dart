import 'dart:async';
import 'dart:convert';

class ReviewDraft {
  final String text;
  final int rating;
  final List<String> pros;
  final List<String> cons;
  ReviewDraft(this.text, this.rating, List<String> pros, List<String> cons)
      : pros = List.unmodifiable(pros), cons = List.unmodifiable(cons);
  String get fingerprint => jsonEncode([text, rating, pros, cons]);
}

/// Serializes writes so an older slow save cannot overwrite a newer draft.
class ReviewAutosaver {
  final Future<void> Function(ReviewDraft) save;
  final void Function(Object) onError;
  final void Function(bool saving)? onState;
  final Duration delay;
  Timer? _timer;
  Future<void> _tail = Future.value();
  ReviewDraft _draft;
  String _saved;
  String? _queued;
  bool _closed = false;

  ReviewAutosaver({required ReviewDraft initial, required this.save,
    required this.onError, this.onState, this.delay = const Duration(milliseconds: 800)})
      : _draft = initial, _saved = initial.fingerprint;

  void update(ReviewDraft draft) {
    if (_closed) return;
    _draft = draft;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(flush()));
  }

  Future<void> flush() {
    _timer?.cancel();
    final draft = _draft;
    final fingerprint = draft.fingerprint;
    if (fingerprint == _queued || (_queued == null && fingerprint == _saved)) return _tail;
    _queued = fingerprint;
    onState?.call(true);
    _tail = _tail.then((_) async {
      try {
        await save(draft);
        _saved = fingerprint;
      } catch (error) {
        onError(error);
      } finally {
        if (_queued == fingerprint) {
          _queued = null;
          onState?.call(false);
        }
      }
    });
    return _tail;
  }

  Future<void> close() {
    _closed = true;
    return flush();
  }
}
