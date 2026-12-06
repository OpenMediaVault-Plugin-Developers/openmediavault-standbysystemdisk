<?php
/**
 * This file is part of openmediavault-standbysystemdisk.
 *
 * openmediavault-standbysystemdisk is free software: you can redistribute it
 * and/or modify it under the terms of the GNU General Public License as
 * published by the Free Software Foundation, either version 3 of the
 * License, or any later version.
 *
 * openmediavault-standbysystemdisk is distributed in the hope that it will be
 * useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with openmediavault-standbysystemdisk. If not, see
 * <http://www.gnu.org/licenses/>.
 */

class OMVModuleStandbySystemDisk extends \OMV\Engine\Module\ServiceAbstract
	implements \OMV\Engine\Notify\IListener, \OMV\Engine\Module\IServiceStatus,
		\OMV\Engine\Module\INotification
{
	/**
	 * Must match the salt state directory srv/salt/omv/deploy/standbysystemdisk.
	 */
	public function getName()
	{
		return "standbysystemdisk";
	}

	public function getDescription()
	{
		return gettext("Keep a bootable standby copy of the system disk.");
	}

	public function getStatus()
	{
		$db = \OMV\Config\Database::getInstance();
		$object = $db->get("conf.service.standbysystemdisk");
		$systemCtl = new \OMV\System\SystemCtl("standbysystemdisk-watch.timer");
		return [
			"name" => $this->getName(),
			"title" => gettext("Standby system disk"),
			"enabled" => $object->get("enable"),
			"running" => $systemCtl->isActive()
		];
	}

	/**
	 * System > Notification > Events entry. The watcher mails root
	 * (forwarded to the configured address) only while this and email
	 * are enabled.
	 */
	public function getNotificationConfig()
	{
		return [[
			"id" => "standbysystemdisk",
			"type" => gettext("System"),
			"title" => gettext("Standby system disk (failed or out-of-date copies, start from the standby)")
		]];
	}

	public function bindListeners(\OMV\Engine\Notify\Dispatcher $dispatcher)
	{
		$dispatcher->addListener(OMV_NOTIFY_MODIFY,
			"org.openmediavault.conf.service.standbysystemdisk",
			[$this, "setDirty"]);
		// The notify flag in config.json follows the notification settings.
		$dispatcher->addListener(OMV_NOTIFY_MODIFY,
			"org.openmediavault.conf.system.notification.email",
			[$this, "setDirty"]);
		$dispatcher->addListener(OMV_NOTIFY_MODIFY,
			"org.openmediavault.conf.system.notification.notification",
			[$this, "setDirty"]);
	}
}
