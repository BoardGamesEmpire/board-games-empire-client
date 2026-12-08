import 'dart:async';

import 'package:flutter/material.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/condition_label.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/copies/money_field.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The copy's form (#1134), which the sheet that adds one and the sheet that
/// edits one hold.
///
/// ## What the form asks
///
/// The copy's condition, where it is physical: the server takes none for a
/// digital one. When it was acquired, as exactly as that is known, and where it
/// came from. What was paid for it, what it is worth, and a note. None is
/// required. Its edition isn't asked (#678).
///
/// Where it came from is sent without the spaces around it. The note is sent as
/// it is written, since its spaces can be Markdown. Either is none when it is
/// only spaces. Lengths are the server's, counted its way.
///
/// Adding and editing share the form. Adding needs no connection, so its button
/// is never gated by one. While a submit is under way the fields are read-only,
/// never disabled, and the button says so.
///
/// ## What is refused
///
/// The form refuses what it can be sure of: a part of a date or an amount that
/// isn't one, a date that hasn't come anywhere yet, and text too long. What
/// nobody touched is never refused, as it isn't sent.
///
/// A date or a currency the server refuses shows at its field, as one the form
/// refuses does: announced, and with the focus on it. The server doesn't say
/// which amount's currency it refused. With two sent it shows at both, and a
/// change of either takes it off both, as that may be the one. Anything else is
/// the banner above the button, until an edit.
///
/// ## The keyboard
///
/// The sheet pads its scroll view by the keyboard's height, which a modal
/// bottom sheet doesn't make room for, so the field being typed in stays in
/// view.
class CopyForm extends StatefulWidget {
  const CopyForm({
    required this.title,
    required this.medium,
    required this.locale,
    required this.currencies,
    required this.latestToday,
    required this.submitLabel,
    required this.progressLabel,
    required this.busy,
    required this.failure,
    required this.onSubmit,
    required this.onEdited,
    this.intro,
    this.base,
    this.onlineOnly = false,
    super.key,
  });

  static const Key sheetKey = Key('copy_form.sheet');
  static const Key conditionKey = Key('copy_form.condition');
  static const Key fromKey = Key('copy_form.from');
  static const Key noteKey = Key('copy_form.note');
  static const Key submitKey = Key('copy_form.submit');
  static const Key failureKey = Key('copy_form.failure');

  /// The names of the date's and the amounts' groups, which their fields' keys
  /// are made from.
  static const String acquired = 'acquired';
  static const String pricePaid = 'pricePaid';
  static const String currentValue = 'currentValue';

  final String title;

  /// A line under the title, or null for none.
  final String? intro;

  final GameMedium medium;

  /// The app's locale, which amounts are written and read in. Read once:
  /// another would read what was typed by other separators.
  final String locale;

  /// The copy to start from, or null for one nothing is known of. Read once.
  final CollectionCopy? base;

  /// The currencies offered first. A new amount starts in the first of them.
  final List<String> currencies;

  final PartialDate Function() latestToday;
  final String submitLabel;
  final String progressLabel;

  /// Whether the submit needs a connection.
  final bool onlineOnly;

  /// Whether a submit is under way, or landed with the sheet about to close.
  final bool busy;

  /// Why the last submit didn't land, where no field shows it.
  final BgeFormFailure? failure;

  /// Takes all a valid form holds.
  final ValueChanged<CopyDraft> onSubmit;

  /// Called on every edit by the user.
  final VoidCallback onEdited;

  @override
  State<CopyForm> createState() => CopyFormState();
}

class CopyFormState extends State<CopyForm> {
  static const String _condition = 'condition';
  static const String _from = 'from';
  static const String _note = 'note';

  /// On a text too long. Its value is how long it is, and the most it can be.
  static const String _tooLong = 'tooLong';

  /// On a date the server refused as later than the copy's removal.
  static const String _dateOrder = 'dateOrder';

  late final PartialDateControl _acquired = PartialDateControl(
    initial: widget.base?.acquiredOn,
    latest: widget.latestToday,
  );

  late final MoneyControl _pricePaid = _money(widget.base?.pricePaid);
  late final MoneyControl _currentValue = _money(widget.base?.currentValue);

  late final FormGroup _form = FormGroup({
    _condition: FormControl<GameCondition>(value: widget.base?.condition),
    CopyForm.acquired: _acquired.group,
    _from: FormControl<String>(
      value: widget.base?.acquiredFrom ?? '',
      validators: [
        _capped(
          GameCollectionRemoteDataSource.maxAcquiredFromLength,
          CopyDraft.trimmedOrNone,
          widget.base?.acquiredFrom,
        ),
      ],
    ),
    CopyForm.pricePaid: _pricePaid.group,
    CopyForm.currentValue: _currentValue.group,
    _note: FormControl<String>(
      value: widget.base?.note ?? '',
      validators: [
        _capped(
          GameCollectionRemoteDataSource.maxNoteLength,
          CopyDraft.writtenOrNone,
          widget.base?.note,
        ),
      ],
    ),
  });

  /// Whether the server refused one of two currencies, and which isn't known.
  bool _oneRefused = false;

  final List<StreamSubscription<Object?>> _subscriptions = [];

  MoneyControl _money(Money? initial) => MoneyControl(
    initial: initial,
    currency: widget.currencies.first,
    locale: widget.locale,
  );

  @override
  void initState() {
    super.initState();
    _subscriptions.addAll([
      _form.valueChanges.listen((_) {
        if (mounted) widget.onEdited();
      }),
      for (final control in [_pricePaid, _currentValue])
        control.group.valueChanges.listen((_) => _onAmountChanged()),
    ]);
  }

  /// A change to either amount may be what makes both fine.
  void _onAmountChanged() {
    if (!mounted || !_oneRefused) return;
    _oneRefused = false;
    _pricePaid.clearRefusal();
    _currentValue.clearRefusal();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _form.dispose();
    super.dispose();
  }

  /// At most [max], counted as the server counts it, of what is sent. What is
  /// [stored] already isn't.
  static Validator<dynamic> _capped(
    int max,
    String? Function(String? typed) sent,
    String? stored,
  ) => Validators.delegate((control) {
    final text = sent(control.value as String?);
    if (text == null || text == sent(stored)) return null;
    final length = serverStringLength(text);
    return length > max ? {_tooLong: (length, max)} : null;
  });

  /// Shows [failure] at its field, and whether it has one. [sent] is what went
  /// out with the edit. [focus] is whether to put the focus there, which is not
  /// the form's to take while something covers it.
  bool refuse(
    CopyEditFailure failure, {
    required Set<CopyField> sent,
    required bool focus,
  }) {
    final landed = switch (failure) {
      CopyEditFailure.dateInFuture => _refuseDate(
        PartialDateErrors.inFuture,
        sent,
      ),
      CopyEditFailure.dateOrder => _refuseDate(_dateOrder, sent),
      CopyEditFailure.currencyUnknown => _refuseCurrency(sent),
      CopyEditFailure.conditionDigital ||
      CopyEditFailure.gone ||
      CopyEditFailure.rejected ||
      CopyEditFailure.failed => false,
    };
    if (!landed) return false;
    if (focus) {
      _form.rejectSubmit();
    } else {
      _form.markAllAsTouched();
    }
    return true;
  }

  bool _refuseDate(String error, Set<CopyField> sent) =>
      sent.contains(CopyField.acquiredOn) && _acquired.refuse(error);

  bool _refuseCurrency(Set<CopyField> sent) {
    final refused = [
      for (final (control, field) in [
        (_pricePaid, CopyField.pricePaid),
        (_currentValue, CopyField.currentValue),
      ])
        if (control.value case final money? when sent.contains(field))
          (control, money.currency),
    ];
    final codes = {for (final (_, code) in refused) code}.toList();
    for (final (control, _) in refused) {
      control.refuseCurrency(codes);
    }
    _oneRefused = codes.length > 1;
    return refused.isNotEmpty;
  }

  CopyDraft get _draft => CopyDraft(
    // As it was, where the form has no field for it.
    condition: _form.control(_condition).value as GameCondition?,
    acquiredOn: _acquired.value,
    acquiredFrom: CopyDraft.trimmedOrNone(
      _form.control(_from).value as String?,
    ),
    pricePaid: _pricePaid.value,
    currentValue: _currentValue.value,
    note: CopyDraft.writtenOrNone(_form.control(_note).value as String?),
  );

  bool _offline(BuildContext context) =>
      widget.onlineOnly && BgeConnectivityScope.offlineOf(context);

  void _submit() {
    if (widget.busy || _offline(context)) return;
    if (!_form.valid) return _form.rejectSubmit();
    widget.onSubmit(_draft);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final theme = Theme.of(context);
    final busy = widget.busy;
    final intro = widget.intro;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        key: CopyForm.sheetKey,
        // As a dialog it has no drag handle above the heading, so it makes
        // the room itself (#762).
        padding: EdgeInsets.only(
          left: tokens.spaceMd,
          top: BgePopupForm.maybeOf(context) == BgePopupForm.dialog
              ? tokens.spaceMd
              : 0,
          right: tokens.spaceMd,
          bottom: tokens.spaceLg,
        ),
        child: ReactiveForm(
          formGroup: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              BgeHeading(
                widget.title,
                headingLevel: 1,
                style: theme.textTheme.titleLarge,
              ),
              if (intro != null) ...[const BgeGap.xs(), Text(intro)],
              const BgeGap.md(),
              if (widget.medium == GameMedium.physical) ...[
                _conditionField(l10n),
                const BgeGap.md(),
              ],
              PartialDateField(
                name: CopyForm.acquired,
                labels: PartialDateLabels(
                  precision: l10n.copyFormAcquiredLabel,
                  year: l10n.copyFormAcquiredYearLabel,
                  month: l10n.copyFormAcquiredMonthLabel,
                  day: l10n.copyFormAcquiredDayLabel,
                ),
                readOnly: busy,
                messages: {
                  _dateOrder: (_) => l10n.copyFormAcquiredAfterRemoval,
                },
              ),
              const BgeGap.md(),
              BgeTextField(
                key: CopyForm.fromKey,
                formControlName: _from,
                label: l10n.copyFormFromLabel,
                readOnly: busy,
                minLines: 1,
                maxLines: 3,
                validationMessages: _lengthMessages(l10n),
              ),
              const BgeGap.md(),
              _moneyField(
                name: CopyForm.pricePaid,
                label: l10n.collectionCopyPricePaidLabel,
                currencyLabel: l10n.copyFormPricePaidCurrencyLabel,
                initial: widget.base?.pricePaid,
              ),
              const BgeGap.md(),
              _moneyField(
                name: CopyForm.currentValue,
                label: l10n.collectionCopyCurrentValueLabel,
                currencyLabel: l10n.copyFormCurrentValueCurrencyLabel,
                initial: widget.base?.currentValue,
              ),
              const BgeGap.md(),
              BgeTextField(
                key: CopyForm.noteKey,
                formControlName: _note,
                label: l10n.collectionCopyNoteLabel,
                readOnly: busy,
                // Prose wraps, and takes a new line from Enter.
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                minLines: 3,
                maxLines: null,
                validationMessages: _lengthMessages(l10n),
              ),
              const BgeGap.lg(),
              BgeFormActions(
                failure: widget.failure,
                action: _submitButton(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _conditionField(GameCollectionLocalizations l10n) =>
      BgeDropdownField<GameCondition?>(
        key: CopyForm.conditionKey,
        formControlName: _condition,
        label: l10n.collectionCopyConditionLabel,
        readOnly: widget.busy,
        items: [
          BgeDropdownItem(value: null, label: l10n.collectionCopyConditionNone),
          for (final condition in GameCondition.values)
            BgeDropdownItem(
              value: condition,
              label: conditionLabel(l10n, condition),
            ),
        ],
      );

  Widget _moneyField({
    required String name,
    required String label,
    required String currencyLabel,
    required Money? initial,
  }) => MoneyField(
    name: name,
    label: label,
    currencyLabel: currencyLabel,
    currencies: currencyChoices([?initial?.currency, ...widget.currencies]),
    locale: widget.locale,
    readOnly: widget.busy,
  );

  static Map<String, String Function(Object)> _lengthMessages(
    GameCollectionLocalizations l10n,
  ) => {
    _tooLong: (lengths) {
      final (length, max) = lengths as (int, int);
      return l10n.copyFormTextTooLong(length, max);
    },
  };

  Widget _submitButton(BuildContext context) {
    final button = BgeSubmitButton(
      key: CopyForm.submitKey,
      label: widget.submitLabel,
      progressLabel: widget.progressLabel,
      submitting: widget.busy,
      onPressed: _offline(context) ? null : _submit,
    );
    if (widget.onlineOnly) {
      return BgeOnlineOnly(enabled: !widget.busy, child: button);
    }
    // As `BgeOnlineOnly` keeps it, with no connection to ask about: a button
    // that disables itself as it sends keeps the focus it had.
    return MergeSemantics(
      child: Semantics(
        enabled: widget.busy ? false : null,
        child: BgeFocusPark(child: button),
      ),
    );
  }
}
