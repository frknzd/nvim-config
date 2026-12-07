:- module(lsp_live, []).
/** <module> Live-buffer support for jamesnvc/lsp_server

Update-safe sidecar (the installed pack is not modified). Loaded by the
Neovim `prolog_ls` cmd after library(lsp_server).

The stock server tracks unsaved edits (lsp_changes:doc_text/2) but most
analysis (xref, definitions, diagnostics) reads the file from disk, so
new symbols only show up after saving. This module:

  * feeds the in-memory buffer text to library(prolog_xref) /
    prolog_open_source/2 via prolog:xref_open_source/2,
  * invalidates the xref cache on every edit via prolog:xref_source_time/2,
  * makes the few predicates that open/3 the file directly use the buffer,
  * publishes diagnostics on didChange (not only open/save),
  * syncs the buffer text on didOpen and forgets it on didClose.
*/

:- use_module(library(prolog_wrap), [wrap_predicate/4]).
:- use_module(library(prolog_xref), [xref_source/1, xref_op/2]).
:- use_module(library(readutil), [read_line_to_codes/2]).
:- use_module(library(rbtrees), [list_to_rbtree/2]).
:- use_module(library(yall)).
:- use_module(library(lsp_server)).
:- use_module(lsp(lsp_changes), [doc_text/2]).
:- use_module(lsp(lsp_utils), [url_path/2]).

:- dynamic doc_version/2.

bump_version(Path) :-
    get_time(T),
    retractall(doc_version(Path, _)),
    assertz(doc_version(Path, T)).

set_text(Path, Text) :-
    atom_codes(Text, Codes),
    retractall(lsp_changes:doc_text(Path, _)),
    assertz(lsp_changes:doc_text(Path, Codes)),
    bump_version(Path).

forget(Path) :-
    retractall(lsp_changes:doc_text(Path, _)),
    retractall(doc_version(Path, _)).

% Buffer for Src, which may be a canonicalised (symlink-resolved) path.
buffer_path(Src, Path) :-
    doc_text(Src, _), !, Path = Src.
buffer_path(Src, Path) :-
    doc_text(Path, _),
    prolog_canonical_source(Path, Src), !.

live_open(Src, Stream) :-
    buffer_path(Src, Path),
    doc_text(Path, Codes),
    open_string(Codes, Stream),
    set_stream(Stream, newline(posix)),
    set_stream(Stream, file_name(Path)).

%  xref / prolog_open_source hooks

:- multifile prolog:xref_open_source/2,
             prolog:xref_source_time/2.

prolog:xref_open_source(Path, Stream) :-
    atom(Path),
    buffer_path(Path, _), !,
    live_open(Path, Stream).

prolog:xref_source_time(Src, Time) :-
    atom(Src),
    buffer_path(Src, Path),
    doc_version(Path, Time), !.

%  Message handling

:- wrap_predicate(lsp_server:handle_msg(Method, Msg, Resp), lsp_live, Wrapped,
                  lsp_live:handle_msg(Method, Msg, Resp, Wrapped)).

handle_msg("textDocument/didOpen", Msg, _Resp, Wrapped) :-
    _{params: _{textDocument: TextDoc}} :< Msg,
    _{uri: Uri, text: Text} :< TextDoc,
    url_path(Uri, Path), !,
    set_text(Path, Text),
    call(Wrapped).
handle_msg("textDocument/didChange", Msg, Resp, _Wrapped) :-
    _{params: _{textDocument: TextDoc, contentChanges: Changes}} :< Msg,
    _{uri: Uri} :< TextDoc,
    url_path(Uri, Path), !,
    lsp_changes:handle_doc_changes(Path, Changes),
    bump_version(Path),
    lsp_server:check_errors_resp(Uri, Resp).
handle_msg("textDocument/didClose", Msg, _Resp, Wrapped) :-
    _{params: _{textDocument: _{uri: Uri}}} :< Msg,
    url_path(Uri, Path), !,
    forget(Path),
    call(Wrapped).
handle_msg(_, _, _, Wrapped) :-
    call(Wrapped).

%  Predicates in the pack that open/3 the file directly

:- wrap_predicate(lsp_utils:clause_in_file_at_position(Clause, Path, Pos),
                  lsp_live, Wrapped,
                  ( lsp_changes:doc_text(Path, _)
                  -> lsp_live:clause_in_buffer_at_position(Clause, Path, Pos)
                  ;  Wrapped )).

clause_in_buffer_at_position(Clause, Path, Position) :-
    xref_source(Path),
    findall(Op, xref_op(Path, Op), Ops),
    setup_call_cleanup(
        live_open(Path, Stream),
        lsp_utils:clause_at_position(Stream, Ops, Clause, Position),
        close(Stream)).

:- wrap_predicate(lsp_reading_source:file_lines_start_end(Path, Ranges),
                  lsp_live, Wrapped,
                  ( lsp_changes:doc_text(Path, _)
                  -> lsp_live:buffer_lines_start_end(Path, Ranges)
                  ;  Wrapped )).

% Same as lsp_reading_source:file_lines_start_end/2, reading the buffer.
buffer_lines_start_end(Path, LineCharRange) :-
    Acc = line_data([], line(1, 0)),
    setup_call_cleanup(
        live_open(Path, Stream),
        ( repeat,
          read_line_to_codes(Stream, Line),
          stream_property(Stream, position(Position)),
          stream_position_data(char_count, Position, NewLineStart),
          arg(2, Acc, line(LastLine, LastLineStart)),
          arg(1, Acc, Data),
          LastLineEnd is NewLineStart - 1,
          nb_setarg(1, Acc, [(LastLineStart-LastLineEnd)-LastLine|Data]),
          NextLine is LastLine + 1,
          nb_setarg(2, Acc, line(NextLine, NewLineStart)),
          Line == end_of_file, !
        ),
        close(Stream)),
    arg(1, Acc, Ranges),
    list_to_rbtree(Ranges, RangeToLine),
    maplist([Range-Ln, Ln-Range]>>true, Ranges, InvRanges),
    list_to_rbtree(InvRanges, LineToRange),
    LineCharRange = RangeToLine-LineToRange.
