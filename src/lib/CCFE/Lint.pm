package CCFE::Lint;

# Structure checks for a parsed menu or form, for `ccfe -k`.  Pure: no terminal,
# no globals.  The parsers accept a lot (a one-line `item { id=A descr=B ... }`
# parses as a single odd id), so this module says what the parsers let through
# that CCFE could never run: an item or form with no action, an item with no
# description, an unknown verb or verb option (CCFE::Action's table), a list
# field whose source is unknown, an empty title.
#
# menu_problems($menu) / form_problems($form) return a list of problems, each
# { where => 'title'|'item'|'field'|'action', index => N, attr => NAME,
#   text => MESSAGE }.  index counts the item/field blocks in file order, which
# is how locate() finds the line.  blocks($text) lists the top-level blocks of
# a menu/form file with their line numbers; locate() turns a problem into a
# line number.

use v5.36;
use CCFE::Action ();

our $VERSION = '3.2';

# The sources a list_cmd may name (json(...) has its own check in the parser).
my %LIST_SOURCE = map { $_ => 1 } qw( command const );
my %LIST_TYPE   = map { $_ => 1 } qw( single-val multi-val );

sub _blank ($v) { return !defined $v || $v !~ /\S/ }

sub menu_problems ($menu) {
    my @p;
    push @p, { where => 'title', text => 'empty title' }
      if _blank( $menu->{title} );
    my $i = 0;
    for my $item ( @{ $menu->{items} || [] } ) {
        my $label = _blank( $item->{id} ) ? '' : qq{ "$item->{id}"};
        my $add   = sub ( $attr, $text ) {
            push @p,
              {
                where => 'item',
                index => $i,
                attr  => $attr,
                text  => "item$label: $text"
              };
        };
        $add->( 'descr', 'no description (descr)' ) if _blank( $item->{descr} );
        if ( _blank( $item->{action} ) ) {
            $add->( 'action', 'no action' );
        }
        else {
            $add->( 'action', $_ )
              for CCFE::Action::lint( $item->{action}, 'menu' );
        }
        $i++;
    }
    return @p;
}

sub form_problems ($form) {
    my @p;
    push @p, { where => 'title', text => 'empty title' }
      if _blank( $form->{title} );
    if ( _blank( $form->{action} ) ) {
        push @p, { where => 'action', text => 'form has no action' };
    }
    else {
        push @p, { where => 'action', text => $_ }
          for CCFE::Action::lint( $form->{action}, 'form' );
    }
    my $i = 0;
    for my $fld ( @{ $form->{fields} || [] } ) {
        my $lc = $fld->{list_cmd};
        if ( defined $lc and length $lc and $lc !~ /\A\s*json\s*\(/i ) {
            my ( $src, $type ) = split /:/, $lc, 3;
            $src  = lc( $src  // '' );
            $type = lc( $type // '' );
            my $label = _blank( $fld->{id} ) ? '' : qq{ "$fld->{id}"};
            my $text;
            if ( !$LIST_SOURCE{$src} ) {
                $text = sprintf
                  'list_cmd source "%s" is unknown (use command:, const: or json(...):)',
                  $src;
            }
            elsif ( !$LIST_TYPE{$type} ) {
                $text = sprintf
                  'list_cmd type "%s" is unknown (use single-val or multi-val)',
                  $type;
            }
            push @p,
              {
                where => 'field',
                index => $i,
                attr  => 'list_cmd',
                text  => "field$label: $text"
              }
              if defined $text;
        }
        $i++;
    }
    return @p;
}

# The top-level blocks of a menu/form text: [ { kind, line, attr => { NAME =>
# line } } ] in order.  Whole-line comments are skipped as the loaders skip
# them.  Braces nest, so an action holding `awk '{print}'` does not end its
# block early.
sub blocks ($text) {
    my ( @out, $cur );
    my $depth = 0;
    my $n     = 0;
    for my $line ( split /\n/, $text, -1 ) {
        $n++;
        next if $line =~ /^\s*#/;
        my $rest = $line;
        if ( $depth == 0 ) {
            next unless $rest =~ s/\A\s*([A-Za-z]+)\s*\{//;
            $cur   = { kind => lc $1, line => $n, attr => {} };
            $depth = 1;
        }
        elsif ( $depth == 1 and $rest =~ /\A\s*([A-Za-z_]+)\s*=/ ) {
            $cur->{attr}{ lc $1 } //= $n;
        }
        for my $ch ( split //, $rest ) {
            $depth++ if $ch eq '{';
            if ( $ch eq '}' ) {
                $depth--;
                if ( $depth == 0 ) {
                    push @out, $cur;
                    last;
                }
            }
        }
    }
    push @out, $cur if $depth > 0 and $cur;
    return \@out;
}

# locate(\@file_blocks, $problem) -> ($file, $line) or ($file) or (): the
# position of the problem.  @file_blocks is [ [ $file, blocks($text) ], ... ]
# in the order the loader reads the files.
sub locate ( $fb, $pr ) {
    my $nth = 0;
    for my $f ( @{$fb} ) {
        my ( $file, $blocks ) = @{$f};
        for my $b ( @{$blocks} ) {
            my $kind = $b->{kind};
            my $hit =
                $pr->{where} eq 'item'  ? $kind eq 'item'
              : $pr->{where} eq 'field' ? $kind eq 'field'
              || $kind eq 'separator'
              : $kind eq $pr->{where};
            next unless $hit;
            if ( defined $pr->{index} ) {
                next unless $nth++ == $pr->{index};
            }
            return ( $file, $b->{attr}{ $pr->{attr} // '' } // $b->{line} );
        }
    }
    return $fb->[0] ? ( $fb->[0][0] ) : ();
}

1;

__END__

=head1 NAME

CCFE::Lint - structure checks for a parsed CCFE menu or form

=head1 SYNOPSIS

    use CCFE::Lint;
    my @problems = CCFE::Lint::menu_problems($menu);
    my @problems = CCFE::Lint::form_problems($form);
    my $blocks   = CCFE::Lint::blocks($file_text);
    my ( $file, $line ) = CCFE::Lint::locate( [ [ $path, $blocks ] ], $problem );

=head1 DESCRIPTION

Used by C<ccfe -k>. The menu and form parsers accept more than CCFE can run;
these checks report an item or form with no action, an item with no
description, an unknown verb or verb option (from the table in
L<CCFE::Action>), a list field whose source is unknown, and an empty title.

=head1 FUNCTIONS

=head2 menu_problems, form_problems

Return a list of C<< { where, index, attr, text } >> hashes.

=head2 blocks

The top-level blocks of a menu or form file text, with their line numbers.

=head2 locate

The file and line of a problem, given the blocks of the files the loader read.

=head1 SEE ALSO

L<CCFE::Action>, L<CCFE::Subst>

=cut
