/// Public Douban Frodo app credentials shared by all app users.
///
/// These values are taken from the public `douban-frodo-export.py` client
/// and are intentionally shipped in the app. Anyone can extract them from a
/// client build; they do not identify a user and are not personal account
/// credentials or secrets. `--dart-define` values override these defaults.
const publicDoubanApiKey = '0dad551ec0f84ed02907ff5c42e8ec70';
const publicDoubanApiSecret = 'bf7dddc7c9cfe6f7';

const doubanApiKey = String.fromEnvironment(
  'DOUBAN_API_KEY',
  defaultValue: publicDoubanApiKey,
);
const doubanApiSecret = String.fromEnvironment(
  'DOUBAN_API_SECRET',
  defaultValue: publicDoubanApiSecret,
);
