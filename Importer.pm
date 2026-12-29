# Importer module for MultiDisc Plugin
# Copyright (C) George Hines 2014-2026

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

package Plugins::MultiDisc::Importer;

use strict;
use warnings;

use Slim::Formats;
use Slim::Formats::Playlists::CUE;
use Slim::Utils::Log;
use Plugins::MultiDisc::Plugin;

# Track dynamically generated wrapper classes so initPlugin is idempotent.
my %registered;

# Ensure Slim::Formats::Playlists::CUE::parse is only wrapped once.
my $cueWrapped = 0;

# Called by Lyrion's PluginManager when the scanner process starts up.
sub initPlugin {
	my $class = shift;

	Slim::Utils::Log::logger('plugin.multidisc')->debug("MultiDisc Importer initialized");

	# Wrap Slim::Formats::Playlists::CUE::parse directly so both external .cue files
	# and embedded CUESHEET tags inside FLAC/APE/WV files pass through checkForSet().
	unless ( $cueWrapped ) {
		no strict 'refs';
		no warnings 'redefine';
		my $origParse = \&Slim::Formats::Playlists::CUE::parse;
		*Slim::Formats::Playlists::CUE::parse = sub {
			my $tracks = $origParse->(@_);
			if ( ref $tracks eq 'HASH' ) {
				foreach my $track ( values %$tracks ) {
					Plugins::MultiDisc::Plugin::checkForSet($track);
				}
			}
			return $tracks;
		};
		$cueWrapped = 1;
	}

	# Dynamically generate thin subclass wrappers in memory for every active
	# non-playlist audio format parser in %Slim::Formats::tagClasses.
	my %snapshot = %Slim::Formats::tagClasses;
	while ( my ($type, $baseClass) = each %snapshot ) {
		next if !$baseClass || $baseClass =~ /::Playlists::/;
		next if $baseClass =~ /^Plugins::MultiDisc::/;
		next unless $baseClass =~ /^Slim::Formats::([A-Za-z0-9_]+)$/;

		my $short   = $1;
		my $wrapper = "Plugins::MultiDisc::Formats::$short";

		unless ( $registered{$wrapper} ) {
			# Load the underlying format parser; skip obsolete entries in %tagClasses
			# (such as Slim::Formats::Shorten) that no longer exist in Lyrion 9.x.
			(my $baseFile = "$baseClass.pm") =~ s{::}{/}g;
			next unless eval { require $baseFile; 1 };

			no strict 'refs';
			@{"${wrapper}::ISA"} = ($baseClass);
			*{"${wrapper}::getTag"} = sub {
				my $self = shift;
				my $tags = $baseClass->getTag(@_);
				Plugins::MultiDisc::Plugin::checkForSet($tags);
				return $tags;
			};

			# Register the virtual wrapper in %INC so Slim::Formats::readTags's
			# runtime `require` finds it immediately without searching disk.
			$INC{"Plugins/MultiDisc/Formats/$short.pm"} = __FILE__;
			$registered{$wrapper} = 1;
		}

		$Slim::Formats::tagClasses{$type} = $wrapper;
	}
}

1;

__END__
