# MultiDisc Plugin for Logitech Media Server
# Copyright (C) George Hines 2026

# This file is part of MultiDisc.
#
# MultiDisc is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
#
# MultiDisc is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with MultiDisc; if not, write to the Free Software
# Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA  02110-1301  USA

package Plugins::MultiDisc::Plugin;

use strict;
use warnings;
use base qw(Slim::Plugin::Base);

use Slim::Utils::Log;
use Slim::Utils::Prefs;

if ( main::WEBUI ) {
	require Plugins::MultiDisc::Settings;
}

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.multidisc',
	defaultLevel => 'ERROR',
	description  => 'PLUGIN_MULTI_DISC',
});

my $prefs = preferences('plugin.multidisc');

$prefs->init({
	set_suffix    => ' - box',
	set_name      => 'SETNAME',
	original_name => 'Original album name:',
});

sub initPlugin {
	my $class = shift;

	$class->SUPER::initPlugin();

	if ( main::WEBUI ) {
		Plugins::MultiDisc::Settings->new;
	}
}

sub getDisplayName {
	return 'PLUGIN_MULTI_DISC';
}

sub _stripSplitBrackets {
	my ($prefix, $suffix) = @_;

	# Strip cross-split bracket pairs (including adjacent brackets like "][CD 1]" or "flight(disc 1)",
	# mismatched/flipped typos, and a single unclosed opener in prefix).
	while ( $prefix =~ s/[\(\[\{]([^\(\[\{\)\]\}]*)$/$1/ ) {
		last unless $suffix =~ s/^([^\(\[\{\)\]\}]*)[\)\]\}\(\[\{]/$1/;
	}

	return ($prefix, $suffix);
}

sub _cleanSegment {
	my $s = shift // '';

	$s =~ s/[\(\[\{]\s*[\)\]\}]//g;
	$s =~ s/^\s+//;
	$s =~ s/\s+$//;
	$s =~ s/^[,\-–—_:;\/]+\s*//;
	$s =~ s/\s*[,\-–—_:;\/]+\s*$//;
	$s =~ s/\s{2,}/ /g;
	$s =~ s/^\s+|\s+$//g;

	return $s;
}

sub _flattenComment {
	my $raw = shift;
	return join('; ', grep { defined && /\S/ } @$raw) if ref $raw eq 'ARRAY';
	return defined $raw ? $raw : '';
}

sub _validDiscRange {
	my ($num, $total) = @_;
	return 0 unless defined $num && $num >= 1 && $num <= 99;
	return 0 if defined $total && ($total < $num || $total > 99);
	return 1;
}

sub checkForSet {
	my $tags = shift;
	return unless ref $tags eq 'HASH';

	my $album = $tags->{'ALBUM'};
	$album = $album->[0] if ref $album eq 'ARRAY';
	return unless defined $album && length $album;

	my $orig_album   = $album;
	my $discnum      = $tags->{'DISC'};
	$discnum         = $discnum->[0] if ref $discnum eq 'ARRAY';
	my $setSuffix    = $prefs->get('set_suffix') // '';
	my $setName      = $prefs->get('set_name') // '';
	my $originalName = $prefs->get('original_name') // '';

	my $existingDisc;
	if ( defined $discnum && $discnum =~ /^\s*(\d+)/ ) {
		$existingDisc = int($1);
	}

	if ( (!defined $discnum || $discnum eq '' || defined $existingDisc) &&
			$album =~ m/^(.*?) (?:^|(?<=[^a-zA-Z])) ((?:CD|disc)(?!-?RW?\b) [\#\.\-_\s]* (\d{1,2}) (?:\s* (?:of|\/) \s* (\d{1,2}))?) (?![a-zA-Z0-9]) (.*)$/xi ) {
		my $rawPrefix = $1;
		my $discpat   = $2;
		my $parsedNum = int($3);
		my $disctotal = defined $4 ? int($4) : undef;
		my $rawSuffix = $5;

		if ( _validDiscRange($parsedNum, $disctotal) && (!defined $existingDisc || $existingDisc == $parsedNum) ) {
			my ($prefixPart, $suffixPart) = _stripSplitBrackets($rawPrefix, $rawSuffix);
			my $cleanAlbum = _cleanSegment($prefixPart);

			# Abort if no album title precedes the disc marker (e.g. "cd1" or "cd1: subdisctitle")
			if ( length $cleanAlbum ) {
				my $subtitle = _cleanSegment($suffixPart);

				$cleanAlbum .= $setSuffix if $setSuffix ne '';
				$tags->{'ALBUM'} = $cleanAlbum;

				if ( !defined $existingDisc ) {
					$tags->{'DISC'}  = $parsedNum;
					$tags->{'DISCC'} = $disctotal if defined $disctotal;
				}
				elsif ( defined $disctotal && $discnum !~ m{/} && (!defined $tags->{'DISCC'} || $tags->{'DISCC'} eq '') ) {
					$tags->{'DISCC'} = $disctotal;
				}

				if ( length $subtitle && (!defined $tags->{'DISCSUBTITLE'} || $tags->{'DISCSUBTITLE'} eq '') ) {
					$tags->{'DISCSUBTITLE'} = $subtitle;
				}

				main::DEBUGLOG && $log->is_debug && $log->debug(
					sprintf("Matched '%s' -> ALBUM='%s', DISC=%s%s%s",
						$orig_album,
						$tags->{'ALBUM'},
						$tags->{'DISC'},
						defined $tags->{'DISCC'} ? ", DISCC=$tags->{'DISCC'}" : '',
						defined $tags->{'DISCSUBTITLE'} ? ", DISCSUBTITLE='$tags->{'DISCSUBTITLE'}'" : '')
				);
			}
			else {
				main::DEBUGLOG && $log->is_debug && $log->debug(
					"Skipped '$orig_album' because no album title precedes '$discpat'"
				);
			}
		}
	}

	my $comment = _flattenComment($tags->{'COMMENT'});
	if ( length $comment && $setName ne '' ) {
		if ( $comment =~ s/\Q$setName\E\s+"([^"]+)"//i
		  || $comment =~ s/\Q$setName\E\s+([^\r\n;]+)//i ) {
			my $override = $1;
			$override =~ s/^\s+|\s+$//g;
			$comment  =~ s/\s{2,}/ /g;
			$comment  =~ s/^\s+|\s+$//g;
			$tags->{'ALBUM'} = $override if length $override;
		}
	}

	if ( $originalName ne '' && $orig_album ne $tags->{'ALBUM'} && index($comment, $originalName) == -1 ) {
		$comment =~ s/\s+$//;
		$tags->{'COMMENT'} = length $comment
			? "$comment $originalName $orig_album"
			: "$originalName $orig_album";
	}

	return;
}

1;

__END__
