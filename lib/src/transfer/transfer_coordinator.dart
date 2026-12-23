import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../services/lifecycle_state_service.dart';
import 'transfer_agent_adapter.dart';
import 'transfer_interaction.dart';
import 'transfer_mcp_adapter.dart';
import 'transfer_profile.dart';
import 'transfer_report.dart';
import 'transfer_request.dart';
import 'transfer_skill_prompt_adapter.dart';

/// Coordinates the expanded direct transfer surface.
///
/// The coordinator owns selector validation, kind dispatch, and report
/// composition. Each kind-specific adapter owns its native discovery,
/// conversion, publication, retirement, and recovery semantics.
final class TransferCoordinator {
  TransferCoordinator({
    required this.state,
    required this.options,
    this.fs = const local.LocalFileSystem(),
    this.interaction = const UnavailableTransferInteraction(),
    TransferSkillPromptAdapter? skillPrompt,
    TransferAgentAdapter? agent,
    TransferMcpAdapter? mcp,
  }) : skillPrompt =
           skillPrompt ??
           TransferSkillPromptAdapter(state: state, options: options, fs: fs),
       agent =
           agent ??
           TransferAgentAdapter(
             state: state,
             options: options,
             fs: fs,
             interaction: interaction,
           ),
       mcp = mcp ?? TransferMcpAdapter(options: options, fs: fs);

  final LifecycleStateService state;
  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final TransferInteraction interaction;
  final TransferSkillPromptAdapter skillPrompt;
  final TransferAgentAdapter agent;
  final TransferMcpAdapter mcp;

  Future<TransferReport> execute(TransferRequest request) async {
    validateTransferRequest(request);
    if (request.sourceKind == TransferResourceKind.mcp) {
      return mcp.execute(request);
    }
    if (request.sourceKind == TransferResourceKind.agent ||
        request.targetKind == TransferResourceKind.agent) {
      return agent.execute(request);
    }
    return skillPrompt.execute(request);
  }
}
