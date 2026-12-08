import 'dart:io' as io;

import 'package:mamba/command.dart';
import 'package:mamba/mamba.dart';
import 'package:mamba/parser.dart';
import 'package:mamba/registry.dart';

/// Renders Agent Resource help in the CRT scanline theme.
///
/// Root help opens with the figlet banner when the terminal is wide enough;
/// every scope is framed by neon scanline rules with the tagline and version
/// sharing one row inside the frame. Sections are introduced by padded,
/// bracketed uppercase badges in darker neon blue. Input grammar keeps its
/// meaning without color: required fragments use angle brackets, optional
/// fragments square brackets, and relationship joins their ASCII operators.
final class CrtHelpFormatter extends HelpFormatter {
  CrtHelpFormatter({required this.version, super.presentation});

  /// The application version rendered into the scanline header.
  final String version;

  static final _chalk = Chalk(level: 3, outputMode: ChalkOutputMode.ansi);
  static final Chalk _neon = _chalk.hex('#00D9FF');
  static final Chalk _deepNeon = _chalk.hex('#1F6FEB');
  static final Chalk _bright = _chalk.hex('#E8F6FF');
  static final Chalk _dim = _chalk.hex('#696969');
  static final Chalk _join = _chalk.hex('#81AC4E');

  static const _bannerWidth = 132;

  static const _banner = r'''
  /$$$$$$                                  /$$           /$$$$$$$
 /$$__  $$                                | $$          | $$__  $$
| $$  \ $$  /$$$$$$   /$$$$$$  /$$$$$$$  /$$$$$$        | $$  \ $$  /$$$$$$   /$$$$$$$  /$$$$$$  /$$   /$$  /$$$$$$   /$$$$$$$  /$$$$$$
| $$$$$$$$ /$$__  $$ /$$__  $$| $$__  $$|_  $$_/        | $$$$$$$/ /$$__  $$ /$$_____/ /$$__  $$| $$  | $$ /$$__  $$ /$$_____/ /$$__  $$
| $$__  $$| $$  \ $$| $$$$$$$$| $$  \ $$  | $$          | $$__  $$| $$$$$$$$|  $$$$$$ | $$  \ $$| $$  | $$| $$  \__/| $$      | $$$$$$$$
| $$  | $$| $$  | $$| $$_____/| $$  | $$  | $$ /$$      | $$  \ $$| $$_____/ \____  $$| $$  | $$| $$  | $$| $$      | $$      | $$_____/
| $$  | $$|  $$$$$$$|  $$$$$$$| $$  | $$  |  $$$$/      | $$  | $$|  $$$$$$$ /$$$$$$$/|  $$$$$$/|  $$$$$$/| $$      |  $$$$$$$|  $$$$$$$
|__/  |__/ \____  $$ \_______/|__/  |__/   \___/        |__/  |__/ \_______/|_______/  \______/  \______/ |__/       \_______/ \_______/
           /$$  \ $$
          |  $$$$$$/
           \______/''';

  // Custom formatters are authoritative for their presentation: Mamba's own
  // NO_COLOR/terminal detection only applies to the default formatter, so
  // unresolved fields fall back to live detection here.
  @override
  bool get color => presentation.color ?? _detectColor();

  @override
  int get width => presentation.width ?? _detectWidth();

  static bool _detectColor() {
    try {
      return io.stdout.hasTerminal &&
          !io.Platform.environment.containsKey('NO_COLOR');
    } catch (_) {
      return false;
    }
  }

  static int _detectWidth() {
    try {
      if (io.stdout.hasTerminal) return io.stdout.terminalColumns;
    } catch (_) {
      // Fall through to the plain default.
    }
    return 80;
  }

  String _style(String text, Chalk style) => color ? style(text) : text;

  String _rule(int ruleWidth) => _style('═' * ruleWidth, _neon);

  int _visibleLength(String text) =>
      text.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '').runes.length;

  String _requiredGrammar(String expression) =>
      '<${_style(expression, _bright)}>';

  String _optionalGrammar(String expression) => '[${_style(expression, _dim)}]';

  @override
  void formatLongDescription(StringBuffer buffer, String longDescription) {
    _badge(buffer, 'ABOUT');
    // Long descriptions are pre-formatted by their author; rewrapping would
    // destroy the task layout, so lines are reproduced verbatim.
    for (final line in longDescription.split('\n')) {
      buffer.writeln('    $line'.trimRight());
    }
  }

  @override
  String format(CommandRegistry registry) {
    final buffer = StringBuffer();
    final ruleWidth = width < _bannerWidth ? width : _bannerWidth;
    final isRoot = registry.parent == null;

    if (isRoot && width > _bannerWidth) {
      buffer
        ..writeln(color ? _neon(_banner) : _banner)
        ..writeln();
    }

    final rule = _rule(ruleWidth);
    buffer.writeln(rule);
    buffer.writeln(_titleRow(registry, ruleWidth));
    buffer.writeln(rule);

    _usageSection(buffer, registry);

    final aliases = _aliases(registry.commandAliases);
    if (aliases.isNotEmpty) {
      _badge(buffer, 'ALIASES');
      buffer.writeln('    $aliases');
    }

    final longDescription = registry.longDescription;
    if (longDescription != null) {
      formatLongDescription(buffer, longDescription);
    }

    _argumentsSection(buffer, registry);
    _flagsSection(buffer, registry);
    _accessorsSection(buffer, registry);
    _optionsSection(buffer, registry);
    _relationshipsSection(buffer, registry);
    _commandsSection(buffer, registry);

    if (isRoot) {
      _badge(buffer, 'HELP');
      _writeEntries(buffer, [
        (
          '${registry.name} <group> --help',
          'the registered surface of one group',
        ),
        ('${registry.name} --version', 'print the version'),
      ]);
    }

    buffer
      ..writeln()
      ..writeln(rule);
    return buffer.toString();
  }

  String _titleRow(CommandRegistry registry, int ruleWidth) {
    final title = registry.parent == null
        ? registry.shortDescription.toUpperCase()
        : '${registry.fullPath.join(' :: ').toUpperCase()} — '
              '${registry.shortDescription}';
    final display = 'v$version';
    final row = '  $title';
    final padding = ruleWidth - _visibleLength(row) - display.length - 1;
    final styled = _style(display, _deepNeon);
    if (padding < 2) return '$row  $styled';
    return '$row${' ' * padding}$styled';
  }

  void _badge(StringBuffer buffer, String title) {
    buffer
      ..writeln()
      ..writeln()
      ..writeln('  ${_style('[ $title ]', _deepNeon)}')
      ..writeln();
  }

  void _writeEntries(StringBuffer buffer, List<(String, String)> entries) {
    if (entries.isEmpty) return;
    final longest = entries
        .map((entry) => _visibleLength(entry.$1))
        .fold(0, (a, b) => a > b ? a : b);
    for (final (grammar, description) in entries) {
      final padding = longest - _visibleLength(grammar);
      final gap = ' ' * (padding + 2);
      buffer.writeln('    $grammar$gap${description.trimRight()}'.trimRight());
    }
  }

  void _usageSection(StringBuffer buffer, CommandRegistry registry) {
    _badge(buffer, 'USAGE');
    final parts = <String>[registry.fullPath.join(' ')];
    if (registry.commandRegistries.isNotEmpty) {
      parts.add(
        registry.defaultCommandPath == null
            ? _requiredGrammar('command')
            : _optionalGrammar('command'),
      );
    }
    parts.addAll(_positionalGrammar(registry));
    parts.add(_optionalGrammar('arguments'));
    buffer.writeln('    ${parts.join(' ')}');

    final defaultPath = registry.defaultCommandPath;
    if (defaultPath != null) {
      final canonical = registry.canonicalCommandPath(
        defaultPath,
        allowGroup: true,
      );
      buffer.writeln(
        '    default: ${[...registry.fullPath, ...canonical].join(' ')}',
      );
    }
  }

  List<String> _positionalGrammar(CommandRegistry registry) {
    return [
      ...registry.mandatoryPositionals.map(
        (positional) => _requiredGrammar(_positionalExpression(positional)),
      ),
      ...registry.discretionaryPositionals.map(
        (positional) => _optionalGrammar(_positionalExpression(positional)),
      ),
      if (registry.variadic case final variadic?)
        _style('-- ${_variadicExpression(variadic)}', _dim),
    ];
  }

  void _argumentsSection(StringBuffer buffer, CommandRegistry registry) {
    final entries = <(String, String)>[
      for (final positional in registry.mandatoryPositionals)
        (
          _requiredGrammar(_positionalExpression(positional)),
          _contractDescription(positional),
        ),
      for (final positional in registry.discretionaryPositionals)
        (
          _optionalGrammar(_positionalExpression(positional)),
          _contractDescription(positional),
        ),
    ];
    final variadic = registry.variadic;
    final variadicDescription = variadic?.description;
    if (variadic != null && variadicDescription != null) {
      entries.add((
        _style('-- ${_variadicExpression(variadic)}', _dim),
        '$variadicDescription (raw trailing arguments; separate from positionals)',
      ));
    }
    if (entries.isEmpty) return;
    _badge(buffer, 'ARGUMENTS');
    _writeEntries(buffer, entries);
  }

  void _flagsSection(StringBuffer buffer, CommandRegistry registry) {
    final entries = <(String, String)>[
      for (final flag in registry.applicableFlags.where((f) => !f.hidden))
        (_flagExpression(flag), _contractDescription(flag)),
      for (final flag in Parser.controlFlags)
        (_namedInput(flag.name, short: flag.short), flag.description ?? ''),
    ];
    _badge(buffer, 'FLAGS');
    _writeEntries(buffer, entries);
  }

  void _accessorsSection(StringBuffer buffer, CommandRegistry registry) {
    final entries = <(String, String)>[];
    for (final accessor in registry.applicableAccessors) {
      _accessorEntries(entries, accessor.name, accessor);
    }
    if (entries.isEmpty) return;
    _badge(buffer, 'ACCESSOR FLAGS');
    _writeEntries(buffer, entries);
  }

  void _accessorEntries(
    List<(String, String)> entries,
    String path,
    AccessorOption accessor,
  ) {
    switch (accessor) {
      case AccessorPrimitiveOption():
        final expression = _valueTakingInput(
          path,
          choices: accessor is ChoiceValidated
              ? (accessor as ChoiceValidated).choices.cast<Enum>()
              : null,
        );
        entries.add((
          accessor is RequiredInput
              ? _requiredGrammar(expression)
              : _optionalGrammar(expression),
          _contractDescription(accessor),
        ));
      case AccessorListOption(hidden: true):
        return;
      case AccessorListOption(:final options):
        for (final option in options) {
          _accessorEntries(entries, '$path.${option.name}', option);
        }
    }
  }

  void _optionsSection(StringBuffer buffer, CommandRegistry registry) {
    final entries = <(String, String)>[
      for (final option in registry.applicableOptions.where((o) => !o.hidden))
        (_optionGrammar(option), _contractDescription(option)),
    ];
    for (final group in registry.pairedOptionGroups) {
      entries.addAll(_groupEntries(group));
    }
    for (final group in registry.selectedOptions) {
      entries.addAll(_groupEntries(group));
    }
    if (entries.isEmpty) return;
    _badge(buffer, 'OPTIONS');
    _writeEntries(buffer, entries);
  }

  // SelectedOptions implements PairedOptionsDefinition, so the selected
  // shape must be tested before the paired shape throughout.
  List<(String, String)> _groupEntries(PairedOptionsDefinition group) {
    final members = group.options;
    final isSelected = group is SelectedOptions;
    final single = isSelected && group.single;
    final joined = isSelected
        ? members.map(_groupMember).join(_style(single ? '|' : ' * ', _join))
        : members.map(_groupMember).join(_style(' & ', _join));
    final relationship = isSelected
        ? (single ? 'select at most one member' : 'select one or more members')
        : 'all members must be supplied together';
    final resolvedDescription =
        group.description ??
        members
            .map((member) => member.description)
            .whereType<String>()
            .join('; ');
    final grammar = group.required
        ? _requiredGrammar(joined)
        : _optionalGrammar(joined);
    return [
      (
        grammar,
        '$resolvedDescription (${group.required ? "required" : "optional"}; $relationship)',
      ),
      for (final member in members)
        (
          _groupMember(member),
          _contractDescription(member, requiredness: false),
        ),
    ];
  }

  void _relationshipsSection(StringBuffer buffer, CommandRegistry registry) {
    final visible = <String>{
      for (final flag in registry.applicableFlags)
        if (!flag.hidden) flag.name,
      for (final option in registry.applicableOptions)
        if (!option.hidden) option.name,
      for (final group in registry.pairedOptionGroups)
        ...group.options.map((member) => member.name),
      for (final group in registry.selectedOptions)
        ...group.options.map((member) => member.name),
    };
    void addLeaves(String path, AccessorOption accessor) {
      switch (accessor) {
        case AccessorPrimitiveOption():
          visible.add(path);
        case AccessorListOption(hidden: true):
          return;
        case AccessorListOption(:final options):
          for (final child in options) {
            addLeaves('$path.${child.name}', child);
          }
      }
    }

    for (final accessor in registry.applicableAccessors) {
      addLeaves(accessor.name, accessor);
    }
    final entries = <(String, String)>[];
    final seen = <String>{};
    for (final entry in registry.conflicts.entries) {
      for (final target in entry.value) {
        if (!visible.contains(entry.key) || !visible.contains(target)) {
          continue;
        }
        final endpoints = [entry.key, target]..sort();
        if (!seen.add(endpoints.join('|'))) continue;
        entries.add((
          '--${entry.key} conflicts with --$target',
          '(explicit occurrences only)',
        ));
      }
    }
    if (entries.isEmpty) return;
    _badge(buffer, 'RELATIONSHIPS');
    _writeEntries(buffer, entries);
  }

  void _commandsSection(StringBuffer buffer, CommandRegistry registry) {
    if (registry.commandRegistries.isEmpty) return;
    _badge(buffer, 'COMMANDS');
    _writeEntries(buffer, [
      for (final command in registry.commandRegistries)
        (_commandName(command), command.shortDescription),
    ]);
  }

  String _commandName(CommandRegistry command) {
    final aliases = _aliases(command.commandAliases);
    return aliases.isEmpty
        ? command.name
        : '${command.name} (aliases: $aliases)';
  }

  String _aliases(List<Alias>? aliases) => [
    for (final alias in aliases ?? const <Alias>[])
      '${alias.name}${alias.deprecated ? ' (deprecated)' : ''}',
  ].join(', ');

  String _positionalExpression(Positional<Object?> positional) {
    final expression = positional is ChoiceValidated
        ? '(${(positional as ChoiceValidated).choices.cast<Enum>().map(_choiceSpelling).join('|')})'
        : positional.name;
    if (positional is! RepeatedPositionalDefinition) return expression;
    final max = (positional as RepeatedPositionalDefinition).max;
    return '$expression{1,$max}';
  }

  String _variadicExpression(Variadic variadic) => switch (variadic) {
    ChoiceVariadic(:final choices) =>
      '(${choices.map(_choiceSpelling).join('|')})',
    NormalVariadic() => '...',
  };

  String _flagExpression(Flag<Object?> flag) {
    final negatable = flag is BooleanFlag && flag.negatable;
    return _namedInput(flag.name, short: flag.short, negatable: negatable);
  }

  String _optionGrammar(Option<Object?> option) {
    final expression = _valueTakingInput(
      option.name,
      short: option.short,
      choices: option is ChoiceValidated
          ? (option as ChoiceValidated).choices.cast<Enum>()
          : null,
    );
    final repeated = option is RepeatableOptionDefinition
        ? '($expression)+'
        : expression;
    return option.isRequired
        ? _requiredGrammar(repeated)
        : _optionalGrammar(repeated);
  }

  String _groupMember(PairOption<Object?> option) {
    final choices = option is ChoiceValidated
        ? (option as ChoiceValidated).choices.cast<Enum>()
        : null;
    final expression = _valueTakingInput(option.name, choices: choices);
    return option is RepeatablePairOption ? '($expression)+' : expression;
  }

  String _valueTakingInput(
    String name, {
    String? short,
    Iterable<Enum>? choices,
  }) {
    final value = choices == null
        ? _valuePlaceholder(name)
        : '(${choices.map(_choiceSpelling).join('|')})';
    return '${_namedInput(name, short: short)} $value';
  }

  String _namedInput(String name, {String? short, bool negatable = false}) {
    final long = negatable ? '--$name|--no-$name' : '--$name';
    return short == null ? long : '-$short|$long';
  }

  String _valuePlaceholder(String name) => name
      .replaceAllMapped(
        RegExp(r'([a-z0-9])([A-Z])'),
        (match) => '${match[1]}_${match[2]}',
      )
      .replaceAll(RegExp(r'[-.]'), '_')
      .toUpperCase();

  String _choiceSpelling(Enum choice) =>
      choice is MambaEnumValue ? (choice as MambaEnumValue).value : choice.name;

  String _contractDescription(
    InputDefinition input, {
    bool requiredness = true,
  }) {
    final details = <String>[
      if (input is Flag) ...[
        input is CountFlag ? 'count' : 'boolean',
        'optional',
      ] else ...[
        switch (valueKindOf(input)) {
          RegistryValueKind.integer => 'integer',
          RegistryValueKind.decimal => 'decimal',
          RegistryValueKind.file => 'file',
          RegistryValueKind.folder => 'folder (trailing separator)',
          RegistryValueKind.path => 'path',
          RegistryValueKind.url => 'hosted URL',
          RegistryValueKind.choice => 'choice',
          RegistryValueKind.string => 'string',
        },
        if (requiredness) input is RequiredInput ? 'required' : 'optional',
      ],
    ];
    if (input is RepeatedPositionalDefinition) {
      final repeated = input;
      details.add(
        'repeated; ${input is RequiredInput ? 1 : 0}..${repeated.max} values',
      );
    } else if (input is RepeatableOptionDefinition ||
        input is RepeatablePairOption) {
      details.add('repeated');
    } else {
      details.add('scalar');
    }
    if ((input is RepeatableOptionDefinition && input.unique) ||
        (input is PositionalUniqueness &&
            (input as PositionalUniqueness).unique)) {
      details.add('unique');
    }
    if (input is ChoiceValidated) {
      details.add(
        'choices: ${(input as ChoiceValidated).choices.cast<Enum>().map(_choiceSpelling).join(', ')}',
      );
    }
    if (input is NumericValueRangeValidated) {
      final range = (input as NumericValueRangeValidated).range;
      if (range?.min != null || range?.max != null) {
        details.add(
          'range: ${range?.min ?? "unbounded"}..${range?.max ?? "unbounded"}',
        );
      }
    }
    if (input is NumericStepValidated &&
        (input as NumericStepValidated).step != null) {
      details.add('step: ${(input as NumericStepValidated).step}');
    }
    if (input is FilePathValidated &&
        (input as FilePathValidated).suffixes.isNotEmpty) {
      details.add(
        'suffixes: ${(input as FilePathValidated).suffixes.join(', ')}',
      );
    }
    if (input is UrlValidated &&
        (input as UrlValidated).allowedSchemes != null) {
      details.add(
        'schemes: ${(input as UrlValidated).allowedSchemes!.join(', ')}',
      );
    }
    if (input is DefaultValue) {
      details.add(
        'default: ${_displayDefault((input as DefaultValue).defaultValue)}',
      );
    } else if (input is BooleanFlag) {
      details.add('default: ${input.defaultValue}');
    } else if (input is CountFlag) {
      details.add('default: 0');
    }
    return [
      if (input.description case final description? when description.isNotEmpty)
        description,
      '(${details.join('; ')})',
    ].join(' ');
  }

  String _displayDefault(Object? value) => switch (value) {
    UrlValue() => '[URL]',
    Enum() => _choiceSpelling(value),
    List() => '[${value.map(_displayDefault).join(', ')}]',
    String() when value.isEmpty => '""',
    _ => '$value',
  };
}
