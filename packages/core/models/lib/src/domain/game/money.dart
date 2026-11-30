import 'package:freezed_annotation/freezed_annotation.dart';

part 'money.freezed.dart';
part 'money.g.dart';

/// An amount of money, as the server carries it: an integer in the currency's
/// smallest unit, with its ISO 4217 code (#1134).
///
/// 49.99 US dollars is `Money(amount: 4999, currency: 'USD')`. The client
/// never turns an amount into a float. What a copy cost, and what it is
/// worth, are the entry owner's alone, so [toString] leaves the amount out.
@freezed
abstract class Money with _$Money {
  const factory Money({
    /// In the currency's smallest unit, zero or more.
    required int amount,

    /// The ISO 4217 code, such as `USD`.
    required String currency,
  }) = _Money;
  const Money._();

  factory Money.fromJson(Map<String, dynamic> json) => _$MoneyFromJson(json);

  /// Names the currency and nothing else: an amount is a private value, and
  /// must not reach a log or a crash report through a printed object.
  @override
  String toString() => 'Money($currency)';
}
