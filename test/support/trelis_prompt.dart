import 'package:agent_resource/components/trelis_prompt_session.dart';
import 'package:trelis/trelis.dart';

/// Creates a deterministic linear Trelis session for scripted prompt tests.
TrelisPromptSession trelisSession(String input, {StringBuffer? output}) =>
    TrelisPromptSession(
      theme: RailTheme(
        io: IoRecipe.scripted(
          input: Stream.value(input),
          output: output ?? StringBuffer(),
        ),
        interaction: const InteractionPreferences(mode: PromptMode.linear),
      ),
    );
