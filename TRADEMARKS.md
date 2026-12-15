# Name and icon

The source code of Ocelot File Manager is free software under the GNU GPL
version 3 (see LICENSE). Its name and icon are not: they tell people that a
build comes from its author, so only the author's builds carry them. LICENSE
says so in its additional terms under GPL section 7(c) and 7(e); this page
explains what that means in practice.

The marks are:

- the names "Ocelot" and "Ocelot File Manager";
- the domain getocelot.app;
- the Ocelot application icon. It is not in this repository: a build from
  this source shows a plain grey folder (`Resources/AppIcon.icon`), which is
  covered by the GPL like the rest of the tree.

## What you may do without asking

- Build the app from this source for yourself or inside your organisation,
  changed or unchanged.
- Fork the repository and pass on the source, changed or unchanged.
- Say what your work is based on or works with: "based on Ocelot File
  Manager", "a fork of Ocelot File Manager", "a plugin for Ocelot".
- Use the name to write about, review, teach or link to the project.

## What needs a different name

- A modified build that you distribute must have its own name and its own
  icon, and must not look like it comes from Ocelot's author.
- A build you distribute that you made yourself from unmodified source must
  say plainly that it is not an official build.
- The names and the icon may not be part of the name, icon, domain or account
  of another app, fork or service, or be used in a way that suggests the
  author made or endorses it.

## Renaming a fork

The app's name and identifiers are set in `project.yml` (`CFBundleName`,
`CFBundleDisplayName`, `PRODUCT_NAME`, the bundle identifiers) and in
`Sources/Engine/AppIdentity.swift` (the bundle identifier, the repository and
the website). Replace `Resources/AppIcon.icon` with your own icon if you like;
the placeholder may stay.

## Questions

For anything this page does not cover, or to ask for permission, write
through https://getocelot.app/contact.html.
