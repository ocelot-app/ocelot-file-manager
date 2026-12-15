# Ocelot Plugin Exception

Version 1.0, 27 October 2026

Copyright (C) 2026 Oleksandr Stepanov

Everyone is permitted to copy and distribute verbatim copies of this
document, but changing it is not allowed.

This Ocelot Plugin Exception (the "Exception") is an additional
permission under section 7 of the GNU General Public License, version 3
("GPLv3"). It applies to Ocelot File Manager as distributed by its
copyright holder with a notice naming this Exception (see the file
LICENSE).

## 0. Definitions

"Ocelot" means Ocelot File Manager, the program licensed under GPLv3 to
which this Exception is attached, including its plugin runtimes.

"Plugin API" means the interfaces Ocelot documents for plugins: the
plugin manifest format, the host API that Ocelot exposes to JavaScript
plugins, and the JSON-RPC protocol that Ocelot speaks to process
plugins, each as described in PLUGINS.md and the PluginSDK of the
Ocelot version in question.

"Plugin" means a work that is designed to be loaded or run by Ocelot and
that interacts with Ocelot only through the Plugin API. A Plugin is not
linked into Ocelot's executable, does not include or modify Ocelot's
source code, and uses no interface of Ocelot other than the Plugin API.
A JavaScript plugin executed by Ocelot's plugin runtime and a process
plugin exchanging messages with Ocelot are both Plugins. A modified
version of Ocelot is not a Plugin.

## 1. Grant of Additional Permission

You have permission to convey a Plugin, and to convey Ocelot combined
with a Plugin, under terms of your choice for the Plugin — including
proprietary terms — even if conveying the combination would otherwise
violate the terms of GPLv3, provided that:

a) the Plugin interacts with Ocelot only through the Plugin API;

b) the Ocelot part of the combination remains under GPLv3 together with
   this Exception, with its source code available as GPLv3 requires;

c) the Exception is not used to convey a modified version of Ocelot
   itself under other terms.

Ocelot's plugin runtime executing a Plugin's code, and a Plugin's use of
the Plugin API, do not by themselves make the Plugin subject to GPLv3.

## 2. No Weakening of Ocelot's License

This Exception grants no permission with respect to Ocelot itself. A
modified version of Ocelot, and any work that uses Ocelot's code other
than through the Plugin API, remains subject to GPLv3 in full.

## 3. Trademarks

This Exception grants no rights to the names "Ocelot" and "Ocelot File
Manager", to the domain getocelot.app or to the Ocelot application icon.
A Plugin may state that it works with Ocelot; it may not suggest that it
is made or endorsed by Ocelot's author.

## 4. Revised Versions

The copyright holder may publish revised versions of this Exception.
Each version of Ocelot names the version of the Exception that applies
to it; a revised version applies to a release only when that release
names it.
