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

sub checkForSet {
	my $tags = shift;
	return unless ref $tags eq 'HASH';

	my $album = $tags->{'ALBUM'};
	return unless defined $album && length $album;

	my $orig_album   = $album;
	my $discnum      = $tags->{'DISC'};
	my $setSuffix    = $prefs->get('set_suffix') // '';
	my $setName      = $prefs->get('set_name') // '';
	my $originalName = $prefs->get('original_name') // '';

	my $existingDisc;
	if ( defined $discnum && $discnum =~ /^\s*(\d+)/ ) {
		$existingDisc = int($1);
	}

	if ( (!defined $discnum || $discnum eq '' || defined $existingDisc) &&
			$album =~ m/(?:^|[^a-zA-Z]) ((?:CD|disc) [\#\.\-_\s]* (\d+) (?:\s* (?:of|\/) \s* (\d+))?)/xi ) {
		my $discpat   = $1;
		my $parsedNum = int($2);
		my $disctotal = defined $3 ? int($3) : undef;

		if ( !defined $existingDisc || $existingDisc == $parsedNum ) {
			$album =~ s/\Q$discpat\E//;

			# Remove empty enclosing brackets
			$album =~ s/[\[\(\{]\s*[\}\)\]]//g;

			# Trim spaces and dangling punctuation
			$album =~ s/\s+$//;
			$album =~ s/\s*[,\-_:]\s*$//;
			$album =~ s/^\s+//;
			$album =~ s/^[,\-_:]\s*//;

			# Clean punctuation adjacent to brackets
			$album =~ s/\s*[\-,:]\s*([:\)\-\]])/$1/g;
			$album =~ s/([:\(\-\[])\s*[\-,:]\s*/$1/g;

			# Collapse multiple spaces
			$album =~ s/\s{2,}/ /g;
			$album =~ s/^\s+|\s+$//g;

			$album .= $setSuffix if $setSuffix ne '';

			$tags->{'ALBUM'} = $album;
			if ( !defined $existingDisc ) {
				$tags->{'DISC'}  = $parsedNum;
				$tags->{'DISCC'} = $disctotal if defined $disctotal;
			}
			elsif ( defined $disctotal && $discnum !~ m{/} && (!defined $tags->{'DISCC'} || $tags->{'DISCC'} eq '') ) {
				$tags->{'DISCC'} = $disctotal;
			}

			main::DEBUGLOG && $log->is_debug && $log->debug(
				sprintf("Matched '%s' -> ALBUM='%s', DISC=%s%s",
					$orig_album, $album, $tags->{'DISC'},
					defined $tags->{'DISCC'} ? ", DISCC=$tags->{'DISCC'}" : '')
			);
		}
	}

	my $comment = defined $tags->{'COMMENT'} ? $tags->{'COMMENT'} : '';
	if ( length $comment && $setName ne '' ) {
		if ( $comment =~ s/\Q$setName\E\s+"([^"]+)"//i
		  || $comment =~ s/\Q$setName\E\s+([^\r\n;]+)//i ) {
			my $override = $1;
			$override =~ s/^\s+|\s+$//g;
			$tags->{'ALBUM'} = $override if length $override;
		}
	}

	if ( $originalName ne '' && $orig_album ne $tags->{'ALBUM'} ) {
		$comment =~ s/\s+$//;
		$tags->{'COMMENT'} = length $comment
			? "$comment $originalName $orig_album"
			: "$originalName $orig_album";
	}

	return;
}

1;

__END__
