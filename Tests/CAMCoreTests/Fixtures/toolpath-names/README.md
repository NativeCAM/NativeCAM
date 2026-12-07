# Toolpath name fixtures

Saved projects whose toolpath names the posts have to clean before they write them into a comment (#373). The
invariant sweep finds where each toolpath starts in a posted file by its name in the toolpath's comment, and the posts
write `"` as `in`, parentheses as braces, and drop anything that isn't printable ASCII (`PostComment.cleaned`).

- `quoted-names.nativecam`: `rough3d-dropped/trench-rest.nativecam` with its toolpaths renamed: a 1/4" rough named
  with an inch mark and parentheses, `Rough the trench with the 1/4" bit (T1)`; a 1/8" rest roughing named
  `Rest rough with 1/8" Upcut End Mill` (the name that tripped #372's false gouge); and a ball finish with an
  apostrophe and curly quotes, `Finish the trench's floor with the “ball” nose`. Each toolpath must be found where it
  starts, through every post, and the rest roughing measured with its own 1/8" bit: no false gouge. It trips nothing,
  so it has no sidecar. Tests: `ToolpathNameCommentTests`, and the sweep runs it as one of its cases.
