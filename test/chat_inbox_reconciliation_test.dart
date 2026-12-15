import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/chat/chat_cubit.dart';
import 'package:silarah/core/cubits/chat/chat_state.dart';

void main() {
  Conversation chat(String id, {bool locked = false, bool history = false}) =>
      Conversation(
        id: id,
        matchName: 'Test',
        matchLastInitial: '',
        contentLocked: locked,
        messages: [
          if (history)
            ChatMessage(
                id: 'message', text: 'test', isMe: true, sentAt: DateTime(2026))
        ],
      );
  test('empty inbox removes the last deleted match', () {
    expect(ChatCubit.mergeInbox([chat('gone')], []), isEmpty);
  });
  test(
      'authoritative list removes deleted chats and preserves retained history',
      () {
    final fresh = ChatCubit.mergeInbox(
        [chat('gone'), chat('keep', history: true)], [chat('keep')]);
    expect(fresh.single.id, 'keep');
    expect(fresh.single.messages.single.text, 'test');
  });
  test('entitlement change redacts retained history', () {
    final fresh = ChatCubit.mergeInbox(
        [chat('keep', history: true)], [chat('keep', locked: true)]);
    expect(fresh.single.messages, isEmpty);
  });
  test('a full first page cannot prove older matches were removed', () {
    final page = List.generate(50, (i) => chat('match$i'));
    final fresh = ChatCubit.mergeInbox([chat('older')], page);
    expect(fresh.last.id, 'older');
    expect(fresh.length, 51);
  });
  test('a larger read detects a replaced match at the page boundary', () {
    final page = List.generate(50, (i) => chat('match$i'));
    final previous = [chat('removed'), ...page.skip(1)];
    final fresh = ChatCubit.mergeInbox(previous, page, limit: 51);
    expect(fresh, page);
  });
}
