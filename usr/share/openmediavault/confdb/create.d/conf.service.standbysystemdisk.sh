#!/usr/bin/env dash
#
# This file is part of openmediavault-standbysystemdisk.
#
# openmediavault-standbysystemdisk is free software: you can redistribute it
# and/or modify it under the terms of the GNU General Public License as
# published by the Free Software Foundation, either version 3 of the
# License, or any later version.
#
# openmediavault-standbysystemdisk is distributed in the hope that it will be
# useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with openmediavault-standbysystemdisk. If not, see
# <http://www.gnu.org/licenses/>.

set -e

# Defaults live only in the datamodel (conf.service.standbysystemdisk.json).
if ! omv-confdbadm exists "conf.service.standbysystemdisk"; then
	omv-confdbadm read --defaults "conf.service.standbysystemdisk" | \
		omv-confdbadm update "conf.service.standbysystemdisk" -
fi

exit 0
