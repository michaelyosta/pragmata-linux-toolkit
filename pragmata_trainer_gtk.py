#!/usr/bin/env python3
"""PRAGMATA Native Linux GTK4 / Libadwaita Trainer Controller.

Communicates bidirectionally with reframework/autorun/pragmata_linux_trainer.lua
via atomic JSON files in reframework/data/ — 100% native Wayland/GTK4, zero Wine focus conflicts.
"""

import json
import os
import subprocess
import sys
import time
from pathlib import Path

try:
    import gi

    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gio, GLib, Gtk
except Exception as exc:
    sys.stderr.write(
        "ERROR: Python GTK4 + Libadwaita bindings are required for the native Linux GUI.\n"
        f"Details: {exc}\n\n"
        "Install them with:\n"
        "  Ubuntu/Debian: sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1\n"
        "  Fedora:        sudo dnf install python3-gobject gtk4 libadwaita\n"
        "  Arch/SteamOS:  sudo pacman -S python-gobject gtk4 libadwaita\n\n"
        "Note: You can still run ./run_pragmata.sh and use the built-in in-game trainer menu (Insert key).\n"
    )
    sys.exit(1)

GAME_DIR = Path(__file__).resolve().parent
DATA_DIR = GAME_DIR / "reframework" / "data"
STATE_FILE = DATA_DIR / "pragmata_trainer_state.json"
CMD_FILE = DATA_DIR / "pragmata_trainer_cmd.json"
CONFIG_FILE = DATA_DIR / "pragmata_trainer_config.json"
LAUNCH_SCRIPT = GAME_DIR / "run_pragmata.sh"
SETUP_SCRIPT = GAME_DIR / "setup.sh"

DEFAULT_CFG = {
    "god_mode": False,
    "inf_health": False,
    "inf_thrust": False,
    "max_hacking_gauge": False,
    "inf_repair_cartridge": False,
    "inf_ammo": False,
    "no_recoil": False,
    "rapid_fire": False,
    "inf_hacking_time": False,
    "super_hacking_damage": False,
    "hacking_damage_mult_on": False,
    "hacking_damage_mult": 2.0,
    "super_damage": False,
    "damage_mult_on": False,
    "damage_mult": 2.0,
    "defense_mult_on": False,
    "defense_mult": 2.0,
    "edit_max_health_on": False,
    "max_health_value": 5000,
    "edit_max_thrust_on": False,
    "max_thrust_value": 5000.0,
    "freeze_puzzle_timer": False,
    "freeze_training_timer": False,
    "game_speed_on": False,
    "game_speed": 2.0,
    "lunafilament_val": 9999999,
    "lunafilament_mult_on": False,
    "lunafilament_mult": 2.0,
    "upgrade_comp_val": 9999999,
    "upgrade_comp_mult_on": False,
    "upgrade_comp_mult": 2.0,
    "pure_lunum_val": 9999999,
    "pure_lunum_mult_on": False,
    "pure_lunum_mult": 2.0,
    "cabin_coins_val": 9999999,
    "cabin_coins_mult_on": False,
    "cabin_coins_mult": 2.0,
}


def is_game_running() -> bool:
    try:
        res = subprocess.run(
            ["pgrep", "-f", r"PRAGMATA\.exe"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return res.returncode == 0
    except Exception:
        return False


def read_json_safe(path: Path):
    try:
        if not path.exists():
            return None
        with path.open("r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def write_json_atomic(path: Path, payload: dict):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


class PragmataTrainerWindow(Adw.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="PRAGMATA Linux Trainer")
        self.set_default_size(640, 780)

        self.cfg = dict(DEFAULT_CFG)
        saved = read_json_safe(CONFIG_FILE)
        if isinstance(saved, dict):
            for k, v in DEFAULT_CFG.items():
                if k in saved and isinstance(saved[k], (bool, int, float)):
                    self.cfg[k] = type(v)(saved[k])

        self.cmd_seq = int(time.time() * 10) % 1000000
        last_cmd = read_json_safe(CMD_FILE)
        if isinstance(last_cmd, dict) and isinstance(last_cmd.get("seq"), int):
            self.cmd_seq = max(self.cmd_seq, last_cmd["seq"])
        else:
            try:
                write_json_atomic(CMD_FILE, {"seq": 0})
            except Exception:
                pass

        self.last_state_rev = -1
        self.updating_ui = False
        self.switches = {}
        self.spins = {}
        self.currency_rows = {}

        self._build_ui()
        GLib.timeout_add(300, self._poll_state)

    def _build_ui(self):
        toolbar_view = Adw.ToolbarView()
        self.set_content(toolbar_view)

        header = Adw.HeaderBar()
        self.stack = Adw.ViewStack()
        switcher = Adw.ViewSwitcher(stack=self.stack, policy=Adw.ViewSwitcherPolicy.WIDE)
        header.set_title_widget(switcher)

        self.launch_btn = Gtk.Button(label="Запустить игру")
        self.launch_btn.add_css_class("suggested-action")
        self.launch_btn.connect("clicked", self._on_launch_game)
        header.pack_start(self.launch_btn)

        reset_btn = Gtk.Button(label="Сбросить всё")
        reset_btn.add_css_class("destructive-action")
        reset_btn.connect("clicked", self._on_reset_all)
        header.pack_end(reset_btn)

        toolbar_view.add_top_bar(header)

        # Optional banner when REFramework dinput8.dll is missing
        self.ref_banner = Adw.Banner(
            title="REFramework (dinput8.dll) не найден — установите его перед запуском",
            button_label="Установить REFramework",
        )
        self.ref_banner.set_revealed(not (GAME_DIR / "dinput8.dll").exists())
        self.ref_banner.connect("button-clicked", self._on_install_reframework)

        # Live Status Bar under header
        status_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        status_box.set_margin_start(16)
        status_box.set_margin_end(16)
        status_box.set_margin_top(10)
        status_box.set_margin_bottom(6)

        top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.status_badge = Gtk.Label(label="● Ожидание подключения к PRAGMATA...")
        self.status_badge.set_xalign(0.0)
        self.status_badge.set_hexpand(True)
        self.status_badge.add_css_class("heading")
        top_row.append(self.status_badge)

        self.hooks_label = Gtk.Label(label="Хуки: —")
        self.hooks_label.add_css_class("dim-label")
        top_row.append(self.hooks_label)
        status_box.append(top_row)

        self.telemetry_label = Gtk.Label(label="HP: —  |  Трастер: —  |  Шкала взлома: —  |  Скорость: x1.0")
        self.telemetry_label.set_xalign(0.0)
        self.telemetry_label.add_css_class("caption")
        self.telemetry_label.add_css_class("dim-label")
        status_box.append(self.telemetry_label)

        self.info_label = Gtk.Label(label="Подсказка: в игре меню REFramework открывается клавишей Insert")
        self.info_label.set_xalign(0.0)
        self.info_label.add_css_class("caption")
        status_box.append(self.info_label)

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        outer.append(self.ref_banner)
        outer.append(status_box)
        outer.append(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL))
        self.stack.set_vexpand(True)
        outer.append(self.stack)
        toolbar_view.set_content(outer)

        self.stack.add_titled_with_icon(
            self._build_combat_page(), "combat", "Бой и оружие", "security-high-symbolic"
        )
        self.stack.add_titled_with_icon(
            self._build_hacking_page(), "hacking", "Взлом и статы", "utilities-terminal-symbolic"
        )
        self.stack.add_titled_with_icon(
            self._build_resources_page(), "resources", "Ресурсы", "starred-symbolic"
        )

    def _make_scrolled_page(self):
        sc = Gtk.ScrolledWindow()
        sc.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        clamp = Adw.Clamp(maximum_size=600)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=16)
        box.set_margin_top(16)
        box.set_margin_bottom(24)
        box.set_margin_start(16)
        box.set_margin_end(16)
        clamp.set_child(box)
        sc.set_child(clamp)
        return sc, box

    def _add_switch(self, group, key, title, subtitle=""):
        row = Adw.SwitchRow(title=title, subtitle=subtitle)
        row.set_active(bool(self.cfg[key]))
        row.connect("notify::active", self._on_switch_toggled, key)
        group.add(row)
        self.switches[key] = row
        return row

    def _add_mult_row(self, group, toggle_key, val_key, title, subtitle, min_v=0.5, max_v=50.0, step=0.5, digits=1):
        row = Adw.ActionRow(title=title, subtitle=subtitle)
        adj = Gtk.Adjustment(
            value=float(self.cfg[val_key]),
            lower=min_v,
            upper=max_v,
            step_increment=step,
            page_increment=step * 2,
        )
        spin = Gtk.SpinButton(adjustment=adj, digits=digits, numeric=True)
        spin.set_valign(Gtk.Align.CENTER)
        spin.set_width_chars(6)
        spin.connect("value-changed", self._on_spin_changed, val_key, digits == 0)

        sw = Gtk.Switch()
        sw.set_active(bool(self.cfg[toggle_key]))
        sw.set_valign(Gtk.Align.CENTER)
        sw.connect("notify::active", self._on_switch_toggled, toggle_key)

        row.add_suffix(spin)
        row.add_suffix(sw)
        group.add(row)
        self.spins[val_key] = spin
        self.switches[toggle_key] = sw
        return row

    def _add_edit_apply_row(self, group, val_key, action_name, title, subtitle, min_v, max_v, step, digits=0, lock_key=None):
        row = Adw.ActionRow(title=title, subtitle=subtitle)
        adj = Gtk.Adjustment(
            value=float(self.cfg[val_key]),
            lower=min_v,
            upper=max_v,
            step_increment=step,
            page_increment=step * 10,
        )
        spin = Gtk.SpinButton(adjustment=adj, digits=digits, numeric=True)
        spin.set_valign(Gtk.Align.CENTER)
        spin.set_width_chars(9)
        spin.connect("value-changed", self._on_spin_changed, val_key, digits == 0)

        btn = Gtk.Button(label="Задать")
        btn.set_valign(Gtk.Align.CENTER)
        btn.connect("clicked", lambda _b: self._send_command(action=action_name))

        row.add_suffix(spin)
        row.add_suffix(btn)
        if lock_key is not None:
            sw = Gtk.Switch()
            sw.set_active(bool(self.cfg[lock_key]))
            sw.set_valign(Gtk.Align.CENTER)
            sw.set_tooltip_text("Фиксировать постоянно")
            sw.connect("notify::active", self._on_switch_toggled, lock_key)
            row.add_suffix(sw)
            self.switches[lock_key] = sw

        group.add(row)
        self.spins[val_key] = spin
        return row

    def _build_combat_page(self):
        sc, box = self._make_scrolled_page()

        g_surv = Adw.PreferencesGroup(title="Выживание")
        self._add_switch(g_surv, "god_mode", "1. God Mode / Игнорировать удары", "Полная неуязвимость без урона и отбрасывания")
        self._add_switch(g_surv, "inf_health", "2. Бесконечное здоровье (HP)", "Постоянно держит HP на максимуме")
        self._add_switch(g_surv, "inf_thrust", "3. Бесконечный трастер (Thrust)", "Трастер не расходуется при рывках и полёте")
        self._add_switch(g_surv, "max_hacking_gauge", "4. Максимальная шкала взлома", "Шкала взлома всегда заполнена на 100%")

        r_rep = Adw.ActionRow(title="5. Бесконечные картриджи ремонта", subtitle="Не тратятся при использовании")
        refill_btn = Gtk.Button(label="Пополнить")
        refill_btn.set_valign(Gtk.Align.CENTER)
        refill_btn.connect("clicked", lambda _b: self._send_command(action="refill_repair"))
        sw_rep = Gtk.Switch(active=bool(self.cfg["inf_repair_cartridge"]), valign=Gtk.Align.CENTER)
        sw_rep.connect("notify::active", self._on_switch_toggled, "inf_repair_cartridge")
        r_rep.add_suffix(refill_btn)
        r_rep.add_suffix(sw_rep)
        g_surv.add(r_rep)
        self.switches["inf_repair_cartridge"] = sw_rep
        box.append(g_surv)

        g_wpn = Adw.PreferencesGroup(title="Оружие")
        self._add_switch(g_wpn, "inf_ammo", "6. Бесконечные патроны", "Включает бесконечный боезапас")
        self._add_switch(g_wpn, "no_recoil", "7. Без отдачи (No Recoil)", "Отключает отдачу камеры и оружия")
        self._add_switch(g_wpn, "rapid_fire", "8. Скорострельность (Rapid Fire)", "Минимальная задержка между выстрелами и быстрая перезарядка")
        box.append(g_wpn)

        g_dmg = Adw.PreferencesGroup(title="Урон и защита")
        self._add_switch(g_dmg, "super_damage", "12. Супер-урон / One Hit Kill", "Огромный урон по врагам с одного попадания")
        self._add_mult_row(g_dmg, "damage_mult_on", "damage_mult", "13. Множитель урона оружия", "Умножает урон ваших атак")
        self._add_mult_row(g_dmg, "defense_mult_on", "defense_mult", "14. Множитель защиты", "Делит входящий урон по игроку")
        box.append(g_dmg)

        return sc

    def _build_hacking_page(self):
        sc, box = self._make_scrolled_page()

        g_hack = Adw.PreferencesGroup(title="Взлом (Hacking)")
        self._add_switch(g_hack, "inf_hacking_time", "9. Бесконечное время взлома", "Останавливает таймер взломанного врага и отключения")
        self._add_switch(g_hack, "super_hacking_damage", "10. Супер-урон взлома", "Мгновенный максимальный урон при успешном взломе")
        self._add_mult_row(g_hack, "hacking_damage_mult_on", "hacking_damage_mult", "11. Множитель урона взлома", "Умножает итоговый урон взлома")
        box.append(g_hack)

        g_stats = Adw.PreferencesGroup(title="Характеристики (переключатель справа — автофиксация)")
        self._add_edit_apply_row(
            g_stats, "max_health_value", "apply_max_hp",
            "15. Макс. здоровье (Edit Max Health)", "Задать новое максимальное HP",
            100, 99999, 100, digits=0, lock_key="edit_max_health_on"
        )
        self._add_edit_apply_row(
            g_stats, "max_thrust_value", "apply_max_thrust",
            "16. Макс. трастер (Edit Max Thrust)", "Задать новую ёмкость трастера",
            50, 50000, 100, digits=0, lock_key="edit_max_thrust_on"
        )
        box.append(g_stats)

        g_timers = Adw.PreferencesGroup(title="Таймеры и скорость")
        self._add_switch(g_timers, "freeze_puzzle_timer", "17. Заморозить таймер головоломок", "Останавливает обратный отсчёт в пазлах")
        self._add_switch(g_timers, "freeze_training_timer", "18. Заморозить таймер тренировок", "Останавливает таймер в миссиях и тренировках")
        self._add_mult_row(
            g_timers, "game_speed_on", "game_speed",
            "19. Скорость игры (Set Game Speed)", "Глобальный множитель времени (via.Application)",
            min_v=0.1, max_v=10.0, step=0.25, digits=2
        )
        box.append(g_timers)

        return sc

    def _build_resources_page(self):
        sc, box = self._make_scrolled_page()

        g_res = Adw.PreferencesGroup(title="Ресурсы и валюты (загрузите сохранение перед изменением)")

        self.currency_rows["lunafilament"] = self._add_edit_apply_row(
            g_res, "lunafilament_val", "apply_lunafilament",
            "20. Луноволокно (Lunafilament)", "Текущее: —", 0, 99999999, 1000, digits=0
        )
        self._add_mult_row(g_res, "lunafilament_mult_on", "lunafilament_mult", "21. Множитель Луноволокна", "Умножает получаемое Луноволокно", min_v=1.0)

        self.currency_rows["upgrade_comp"] = self._add_edit_apply_row(
            g_res, "upgrade_comp_val", "apply_upgrade_comp",
            "22. Компоненты для улучшения", "Текущее: —", 0, 99999999, 100, digits=0
        )
        self._add_mult_row(g_res, "upgrade_comp_mult_on", "upgrade_comp_mult", "23. Множитель Компонентов", "Умножает получаемые компоненты", min_v=1.0)

        self.currency_rows["pure_lunum"] = self._add_edit_apply_row(
            g_res, "pure_lunum_val", "apply_pure_lunum",
            "24. Чистый лунит (Pure Lunum)", "Текущее: —", 0, 99999999, 100, digits=0
        )
        self._add_mult_row(g_res, "pure_lunum_mult_on", "pure_lunum_mult", "25. Множитель Чистого лунита", "Умножает получаемый Чистый лунит", min_v=1.0)

        self.currency_rows["cabin_coins"] = self._add_edit_apply_row(
            g_res, "cabin_coins_val", "apply_cabin_coins",
            "26. Жетон Кубика (Cabin Coins)", "Текущее: —", 0, 99999999, 100, digits=0
        )
        self._add_mult_row(g_res, "cabin_coins_mult_on", "cabin_coins_mult", "27. Множитель Жетонов Кубика", "Умножает получаемые Жетоны Кубика", min_v=1.0)
        box.append(g_res)

        g_diag = Adw.PreferencesGroup(title="Диагностика REFramework")
        self.diag_row = Adw.ActionRow(title="Определённые ID предметов", subtitle="Ожидание данных из игры...")
        refresh_btn = Gtk.Button(label="Обновить каталог")
        refresh_btn.set_valign(Gtk.Align.CENTER)
        refresh_btn.connect("clicked", lambda _b: self._send_command(action="rediscover_items"))
        self.diag_row.add_suffix(refresh_btn)
        g_diag.add(self.diag_row)
        box.append(g_diag)

        return sc

    def _on_install_reframework(self, _banner):
        if not SETUP_SCRIPT.exists():
            self.info_label.set_text(f"Скрипт {SETUP_SCRIPT.name} не найден")
            return
        self.info_label.set_text("Скачивание свежего REFramework nightly...")
        self.ref_banner.set_sensitive(False)
        subprocess.Popen(
            [str(SETUP_SCRIPT), "--force-reframework"],
            cwd=str(GAME_DIR),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    def _on_switch_toggled(self, widget, _pspec, key):
        if self.updating_ui:
            return
        self.cfg[key] = bool(widget.get_active())
        self._send_command()

    def _on_spin_changed(self, spin, key, is_int):
        if self.updating_ui:
            return
        val = int(round(spin.get_value())) if is_int else round(float(spin.get_value()), 2)
        self.cfg[key] = val
        self._send_command()

    def _on_reset_all(self, _btn):
        self.updating_ui = True
        for k, v in DEFAULT_CFG.items():
            if isinstance(v, bool):
                self.cfg[k] = False
                if k in self.switches:
                    self.switches[k].set_active(False)
        self.updating_ui = False
        self._send_command(action="reset_all")

    def _on_launch_game(self, _btn):
        if is_game_running():
            self.info_label.set_text("PRAGMATA.exe уже запущена")
            return
        if not LAUNCH_SCRIPT.exists():
            self.info_label.set_text(f"Не найден скрипт {LAUNCH_SCRIPT}")
            return
        subprocess.Popen(
            [str(LAUNCH_SCRIPT)],
            cwd=str(GAME_DIR),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        self.info_label.set_text("Запуск PRAGMATA через Proton + REFramework...")

    def _send_command(self, action=None):
        self.cmd_seq += 1
        payload = {
            "seq": self.cmd_seq,
            "ts": time.time(),
            "cfg": self.cfg,
        }
        if action:
            payload["action"] = action
        try:
            write_json_atomic(CMD_FILE, payload)
        except Exception as e:
            self.info_label.set_text(f"Ошибка записи команды: {e}")

    def _poll_state(self):
        has_ref = (GAME_DIR / "dinput8.dll").exists()
        self.ref_banner.set_revealed(not has_ref)
        if has_ref:
            self.ref_banner.set_sensitive(True)

        running = is_game_running()
        self.launch_btn.set_sensitive(not running)
        self.launch_btn.set_label("Игра запущена" if running else "Запустить игру")

        state = read_json_safe(STATE_FILE)
        fresh = False
        if state and STATE_FILE.exists():
            age = time.time() - STATE_FILE.stat().st_mtime
            fresh = running and (age < 5.0)

        if not fresh or not isinstance(state, dict):
            if running:
                self.status_badge.set_text("● Игра запускается, ожидание REFramework Lua...")
            else:
                self.status_badge.set_text("● Игра не запущена (настройки сохраняются и применятся при старте)")
            return True

        tel = state.get("telemetry", {})
        in_game = bool(tel.get("in_game", False))
        hooks_ok = state.get("hooks_ok", 0)
        hooks_total = state.get("hooks_total", 0)

        self.status_badge.set_text(
            "● Подключено: В игре" if in_game else "● Подключено: Главное меню / загрузка"
        )
        self.hooks_label.set_text(f"Хуки: {hooks_ok}/{hooks_total}")

        if in_game:
            self.telemetry_label.set_text(
                f"HP: {tel.get('hp', 0)}/{tel.get('max_hp', 0)}  |  "
                f"Трастер: {tel.get('thrust', 0):.0f}/{tel.get('max_thrust', 0):.0f}  |  "
                f"Взлом: {tel.get('hacking_gauge', 0):.0f}/{tel.get('hacking_gauge_max', 0):.0f}  |  "
                f"Ремонт: {tel.get('repair_cartridge', 0)}  |  Скорость: x{tel.get('game_speed', 1.0):.2f}"
            )
        else:
            self.telemetry_label.set_text(
                f"Загрузите сохранение, чтобы увидеть статы  |  Скорость: x{tel.get('game_speed', 1.0):.2f}"
            )

        msg = tel.get("last_message")
        if msg:
            self.info_label.set_text(f"Движок: {msg}  (меню в игре: Insert)")

        for key in ("lunafilament", "upgrade_comp", "pure_lunum", "cabin_coins"):
            row = self.currency_rows.get(key)
            if row:
                row.set_subtitle(f"Текущее в инвентаре: {tel.get(key, 0)}")

        ids = state.get("item_ids", {})
        if isinstance(ids, dict) and ids:
            parts = [f"{k}={v}" for k, v in sorted(ids.items()) if v]
            self.diag_row.set_subtitle(", ".join(parts) if parts else "Каталог пуст")

        game_rev = state.get("rev", 0)
        game_last_seq = state.get("last_cmd_seq", 0)
        remote_cfg = state.get("cfg")
        if isinstance(remote_cfg, dict) and game_rev != self.last_state_rev and game_last_seq >= self.cmd_seq:
            self.last_state_rev = game_rev
            self.updating_ui = True
            for k, v in DEFAULT_CFG.items():
                if k in remote_cfg:
                    val = type(v)(remote_cfg[k])
                    self.cfg[k] = val
                    if k in self.switches:
                        self.switches[k].set_active(bool(val))
                    elif k in self.spins:
                        self.spins[k].set_value(float(val))
            self.updating_ui = False

        return True


class PragmataTrainerApp(Adw.Application):
    def __init__(self):
        super().__init__(application_id="local.pragmata.LinuxTrainer", flags=Gio.ApplicationFlags.FLAGS_NONE)

    def do_activate(self):
        Adw.StyleManager.get_default().set_color_scheme(Adw.ColorScheme.FORCE_DARK)
        win = self.props.active_window
        if not win:
            win = PragmataTrainerWindow(self)
        win.present()


def main():
    app = PragmataTrainerApp()
    return app.run(sys.argv)


if __name__ == "__main__":
    sys.exit(main())
