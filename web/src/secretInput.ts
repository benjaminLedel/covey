// Attributes for an input that holds a secret value (#665).
//
// A text field for the key followed by a password field for the value is the
// shape a browser's password manager reads as a login form. It then offers to
// store "key / value" for the site, and the next time the value field turns
// into a password field it fills it with the stored, older value — behind dots,
// so nothing looks wrong, and the save writes the old key. new-password tells
// the browser this is a value being set, never one to fill in; the data-*
// hints are what 1Password and LastPass read instead.
export const secretValueInput = {
  autoComplete: "new-password",
  "data-1p-ignore": true,
  "data-lpignore": "true",
} as const;

// The key beside it is a name, not a username.
export const secretKeyInput = {
  autoComplete: "off",
  "data-1p-ignore": true,
  "data-lpignore": "true",
} as const;
