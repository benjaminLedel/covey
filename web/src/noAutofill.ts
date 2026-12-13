/* Inputs that hold a secret's value, not the user's own password (#665).
 *
 * A text field ("key") followed by a password field is the shape a browser's
 * password manager reads as a login form. Once it stored "key / value" as a
 * login for the site, ticking "sensitive" turned the value field into a
 * password field it refilled with the stored, older value — behind dots, so
 * "Save" wrote the old key. These attributes keep the browser and the common
 * third-party managers out of both fields. */

/** For an input that holds a secret's value. */
export const secretValueProps = {
  autoComplete: "new-password",
  "data-1p-ignore": "true",
  "data-lpignore": "true",
  "data-bwignore": "true",
} as const;

/** For the name beside it, which is no username either. */
export const secretKeyProps = {
  autoComplete: "off",
  "data-1p-ignore": "true",
  "data-lpignore": "true",
  "data-bwignore": "true",
} as const;
