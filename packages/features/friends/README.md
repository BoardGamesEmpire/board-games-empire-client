# friends

Your friends on the active server (#1213), and finding people to befriend
(#1212). Online-only: nothing here is stored on the device.

## Shape

- `FriendshipStore`: one in-memory list of every friendship the signed-in
  user is in, in every status, read in full from the server. There is one
  per user session, and every screen reads it and acts through it, so an
  action taken on one screen shows on the other (#1212).
- `FriendshipStoreInstaller`: registers the store in the user scope, so it
  ends with the session.
- `friendRelationOf`: what one friendship row means to the signed-in user.
  A declined or withdrawn row is no relationship at all, and a blocked one
  is never explained.
