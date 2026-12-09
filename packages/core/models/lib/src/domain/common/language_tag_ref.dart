import 'package:freezed_annotation/freezed_annotation.dart';

part 'language_tag_ref.freezed.dart';
part 'language_tag_ref.g.dart';

/// A language tag as the server names it: enough to say which one, and to
/// show it.
///
/// A DataGateway's language link and the language catalogue carry one, and so
/// does a household, for the language it plays in (#123).
@freezed
abstract class LanguageTagRef with _$LanguageTagRef {
  const factory LanguageTagRef({
    required String id,

    /// The canonical BCP 47 tag, such as `pt-BR`.
    required String tag,

    /// The tag's display name, such as `Portuguese (Brazil)`.
    required String name,
  }) = _LanguageTagRef;

  factory LanguageTagRef.fromJson(Map<String, dynamic> json) =>
      _$LanguageTagRefFromJson(json);
}
