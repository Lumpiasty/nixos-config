# Nested KWin (Wayland backend): grab the host pointer while a client has the
# pointer locked, instead of only on Right Ctrl. Without the grab KWin creates
# no relative pointer, so a locked client (any shooter) gets no mouse motion.
# Used only for the streamed Plasma session, see modules/system/game-streaming.nix.
{ kdePackages }:

kdePackages.kwin.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./kwin-nested-auto-grab.patch ];
})
