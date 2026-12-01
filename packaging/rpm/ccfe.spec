# RPM spec for CCFE (RHEL/Fedora/clones).
#
# Mirrors the Debian package: a self-contained tree under <prefix>/lib/ccfe
# staged by the upstream installer, with a symlink on PATH.  CCFE resolves its
# paths at runtime from the binary location, so nothing is templated.
#
# Build with `make rpm` from the repo root (needs rpm-build + perl), or by hand:
#   rpmbuild -ba packaging/rpm/ccfe.spec   # after placing a source tarball

Name:           ccfe
Version:        3.2
Release:        1%{?dist}
Summary:        Curses Command Front-end
License:        GPLv2+
URL:            https://github.com/OpenDigitalCC/ccfe
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
BuildRequires:  perl
Requires:       perl >= 5.36.0
Requires:       perl-Curses
Recommends:     perl(Text::CharWidth)
Recommends:     perl(Authen::PAM)
Recommends:     perl(IO::Socket::SSL)

%description
CCFE puts an interactive, screen-oriented front-end on command-line scripts
and commands: it prompts for the information a command needs, driven by plain
declarative menu and form files. Modelled on AIX's SMIT, it offers optional
colour theming and a restricted mode for constrained logins. It depends only
on Perl and the Curses module.

%prep
%autosetup

%build
perl -c src/ccfe.pl

%install
cd src && sh install.sh -b -p %{buildroot}%{_prefix}/lib/ccfe
mkdir -p %{buildroot}%{_bindir}
ln -sf ../lib/ccfe/bin/ccfe %{buildroot}%{_bindir}/ccfe
ln -sf ../lib/ccfe/bin/ccfe-build %{buildroot}%{_bindir}/ccfe-build
ln -sf ../lib/ccfe/bin/ccfe-login %{buildroot}%{_bindir}/ccfe-login
ln -sf ../lib/ccfe/bin/ccfe-gen %{buildroot}%{_bindir}/ccfe-gen
ln -sf ../lib/ccfe/bin/ccfe-web %{buildroot}%{_bindir}/ccfe-web
# Man pages on the MANPATH.  Copied, not symlinked: rpm's man-page compression
# would otherwise leave a dangling link to an uncompressed target.
mkdir -p %{buildroot}%{_mandir}/man1 %{buildroot}%{_mandir}/man5
cp %{buildroot}%{_prefix}/lib/ccfe/man/man1/ccfe.1 \
   %{buildroot}%{_prefix}/lib/ccfe/man/man1/ccfe-gen.1 \
   %{buildroot}%{_prefix}/lib/ccfe/man/man1/ccfe-web.1 \
   %{buildroot}%{_mandir}/man1/
cp %{buildroot}%{_prefix}/lib/ccfe/man/man5/ccfe.conf.5 \
   %{buildroot}%{_prefix}/lib/ccfe/man/man5/ccfe_form.5 \
   %{buildroot}%{_prefix}/lib/ccfe/man/man5/ccfe_menu.5 \
   %{buildroot}%{_prefix}/lib/ccfe/man/man5/ccfe_help.5 \
   %{buildroot}%{_mandir}/man5/
# The system config is a real config file under /etc; the program tree's
# etc/ccfe.conf (where ccfe looks) is a symlink to it.
mkdir -p %{buildroot}%{_sysconfdir}/ccfe
mv %{buildroot}%{_prefix}/lib/ccfe/etc/ccfe.conf %{buildroot}%{_sysconfdir}/ccfe/ccfe.conf
ln -sf /etc/ccfe/ccfe.conf %{buildroot}%{_prefix}/lib/ccfe/etc/ccfe.conf

%files
%{_prefix}/lib/ccfe
%{_bindir}/ccfe
%{_bindir}/ccfe-build
%{_bindir}/ccfe-login
%{_bindir}/ccfe-gen
%{_bindir}/ccfe-web
%{_mandir}/man1/ccfe.1*
%{_mandir}/man1/ccfe-gen.1*
%{_mandir}/man1/ccfe-web.1*
%{_mandir}/man5/ccfe.conf.5*
%{_mandir}/man5/ccfe_form.5*
%{_mandir}/man5/ccfe_menu.5*
%{_mandir}/man5/ccfe_help.5*
%dir %attr(0755,root,root) %{_sysconfdir}/ccfe
%config(noreplace) /etc/ccfe/ccfe.conf
%license src/COPYING
%doc README.MD

%changelog
* Tue Dec 01 2026 CCFE maintainers <ccfedevel@gmail.com> - 3.2-1
- CCFE 3.2: ccfe-gen tools and ccfe-gen mcp write menus and forms from a
  description of tools and from the tools of an MCP server; install-instance
  installs the instance's own configuration (--conf, or NAME.conf in the
  tree); test-instance gives an ordinary account a restricted instance to
  test against.

* Tue Dec 01 2026 CCFE maintainers <ccfedevel@gmail.com> - 3.1-1
- CCFE 3.1: ccfe-web serves an instance as a web page (menus, forms, lists
  and command output as HTML, a terminal pane for system: and exec:), with a
  system login, https and an interface for an assistant. ccfe publishes each
  screen as JSON for it.

* Fri Oct 23 2026 CCFE maintainers <ccfedevel@gmail.com> - 3.0-1
- CCFE 3.0: shell-safe field substitution by default (%%r{} for raw),
  shell-free run(argv) and a restricted mode that is a real boundary, a
  JSON output filter and JSON pick-lists, ccfe-gen for ctrl-exec operator
  menus, instance install, a stricter ccfe -k, a private log, and
  documentation rewritten against the code. See MIGRATION.md.

* Fri Jun 12 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.4-1
- CCFE 2.4: runtime config reload; colour-theme and key-map switching from the
  menu (shipped keymap presets classic/safe/nano/mc; bindings now accept
  Meta/Alt and Ctrl chords, not only function keys); menu/form search;
  file-polled notifications (notify_file); object-ownership management via
  ccfe-build; and a "run CCFE at login" kiosk setup (the -R/--restricted flag
  plus the ccfe-login helper and its config menu).  No file-format changes.

* Fri Jun 12 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.3.1-1
- CCFE 2.3.1: fixes a menu rendering bug where a long top{} description
  collided with the menu; the top-message area now follows the wrapped message
  height and the mouse click mapping was updated to match.

* Fri Jun 12 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.3-1
- CCFE 2.3: config variables (a variables{} section, $NAME substitution into
  actions and list commands); a guided configuration wizard (ccfe config); menu
  item editing in the builder; a docker-compose "remembered commands" shell;
  the output browser fills its pane under a theme; a missing exec: command
  shows a pop-up; internal break-up of the oversized ccfe.pl subs.  No
  file-format changes.

* Thu Jun 11 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.2-1
- CCFE 2.2: completes the de-globalisation onto pure CCFE::* modules and an
  explicit $ctx (ccfe.pl now runs under use v5.36, requires Perl >= 5.36);
  warnings routed to the log so they cannot corrupt the TUI; M8 close-out
  audit fixes.

* Thu Jun 11 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.1.1-1
- CCFE 2.1.1: terminal-resize reflow, display-column (wide-char) layout, full
  colour palette + panel theme, opt-in mouse, --dump/--plugins, and an internal
  de-globalisation onto pure CCFE::* modules (requires Perl >= 5.36).

* Thu Jun 11 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.1-1
- CCFE 2.1: terminal-resize reflow; display-column (wide-char) layout; full
  colour palette and panel theme; opt-in mouse; --dump and --plugins.

* Wed Jun 10 2026 CCFE maintainers <ccfedevel@gmail.com> - 2.0-1
- CCFE 2.0: reorganised layout, runtime path resolution, restricted mode,
  optional colour with SMIT themes, and the -k linter.
