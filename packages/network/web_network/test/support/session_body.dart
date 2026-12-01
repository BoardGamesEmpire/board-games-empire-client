/// The session endpoint's answer while the cookie is [userId]'s.
Map<String, Object?> sessionBodyOf(String userId) => {
  'session': {
    'id': 'sess-$userId',
    'token': 'tok-$userId',
    'expiresAt': '2099-01-01T00:00:00.000Z',
    'userId': userId,
  },
  'user': {
    'id': userId,
    'name': 'name-$userId',
    'email': '$userId@example.com',
    'emailVerified': true,
    'createdAt': '2024-01-01T00:00:00.000Z',
    'updatedAt': '2024-01-01T00:00:00.000Z',
  },
};
