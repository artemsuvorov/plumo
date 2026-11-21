import '../../search/domain/title_search.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/link_resolution.dart';
import 'relocated_links.dart';
import 'vault_scanner.dart';

/// How many notes a suggestion list shows at most.
const int linkSuggestionLimit = 8;

/// The notes to suggest for [query], best first, from [notes]: what the
/// vault's catalog lists, which may be behind the files. Only for showing;
/// the link itself comes from [revalidatedLinkTarget].
List<TitleMatch> linkSuggestions(Iterable<VaultPath> notes, String query) =>
    matchTitles(notes, query).take(linkSuggestionLimit).toList();

/// The target to write in a link in [from] to [chosen], decided against
/// the vault's notes as its folders list them now, never against the index
/// alone (owner, 2026-11-21): the bare title when it leads to [chosen]
/// alone, otherwise the shortest path that does (ADR-011, section 8,
/// step 3). Null when [chosen] no longer exists, or when not even its full
/// path leads to it alone.
Future<String?> revalidatedLinkTarget(
  VaultScanner scanner,
  VaultPath chosen, {
  required VaultPath from,
}) async {
  final List<VaultPath> notes = await scanner.listNotes();
  if (!notes.contains(chosen)) {
    return null;
  }
  return newLinkTarget(chosen, from: from, resolver: NoteLinkResolver(notes));
}
