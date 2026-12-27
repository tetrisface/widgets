"""What players' economies reached in past games, for the Eco Build Orders widget to compare its plan with.

Reads the team statistics at the end of every replay (.sdfz): the engine stores each team's metal
made so far every 15 seconds. Writes, per game setup, the metal income at minute 5, 10 and 15 of
the best team in ten and of the median team, as a Lua table the widget loads. No player names
are stored.

Usage: python scripts/eco_replay_stats.py [--demos DIR] [--out FILE] [--jobs N]
"""
import argparse
import gzip
import os
import re
import statistics
import struct
import sys
from multiprocessing import Pool

HEADER = struct.Struct('<16s i i 256s 16s Q i i i i i i i i i i i i')
HEADER_NAMES = ['magic', 'version', 'headerSize', 'versionString', 'gameID', 'unixTime', 'scriptSize', 'demoStreamSize',
                'gameTime', 'wallclockTime', 'numPlayers', 'playerStatSize', 'playerStatElemSize', 'numTeams',
                'teamStatSize', 'teamStatElemSize', 'teamStatPeriod', 'winningAllyTeamsSize']
# frame, then metal used, energy used, metal produced, ... (TeamStatistics.h); only two fields are read.
STAT = struct.Struct('<i 12f 7i')
FRAME, METAL_PRODUCED = 0, 3
GAME_SPEED = 30
MINUTES = (5, 10, 15)
INCOME_SECONDS = 30  # the income at a minute is the mean over this long before it
# The mod options a setup is told apart by: with other values the same build order gives another economy.
SETUP_OPTIONS = ('startmetal', 'startenergy', 'multiplier_resourceincome', 'multiplier_buildpower', 'quick_start')
TWEAK_OPTION = re.compile(r'^tweak(defs|units)\d*$')


def read_replay(path):
    """The start script and, per team, the samples (frame, metal produced)."""
    with gzip.open(path, 'rb') as stream:
        header = dict(zip(HEADER_NAMES, HEADER.unpack(stream.read(HEADER.size))))
        if not header['magic'].startswith(b'spring demofile') or header['teamStatElemSize'] != STAT.size:
            raise ValueError('not a replay with team statistics')
        stream.read(header['headerSize'] - HEADER.size)
        script = stream.read(header['scriptSize']).decode('utf-8', 'replace')
        stream.seek(header['demoStreamSize'] + header['winningAllyTeamsSize'] + header['playerStatSize'], os.SEEK_CUR)
        counts = struct.unpack('<%di' % header['numTeams'], stream.read(4 * header['numTeams']))
        teams = []
        for count in counts:
            samples = [STAT.unpack(stream.read(STAT.size)) for _ in range(count)]
            teams.append([(sample[FRAME], sample[METAL_PRODUCED]) for sample in samples])
    return script, teams


def sections(script):
    """The start script's sections as (name, {key: value}), names and keys in lower case."""
    for name, body in re.findall(r'\[(\w+)\]\s*\{([^{}]*)\}', script):
        yield name.lower(), {key.lower(): value for key, value in re.findall(r'(\w+)=([^;]*);', body)}


def plain(value):
    """A mod option's value as the widget writes it: numbers without trailing zeros."""
    try:
        return '%.6g' % float(value)
    except ValueError:
        return value


def setup_key(script):
    """Map and the mod options that change an economy. The widget builds the same key in a game."""
    options, map_name = {}, re.search(r'mapname=([^;]*);', script, re.I)
    for name, pairs in sections(script):
        if name == 'modoptions':
            options = pairs
    tweaked = any(TWEAK_OPTION.match(key) and value for key, value in options.items())
    values = [plain(options.get(key, '')) for key in SETUP_OPTIONS]
    return '|'.join([map_name.group(1) if map_name else ''] + values + ['tweaks' if tweaked else 'plain'])


def human_teams(script):
    """Teams a player (no spectator, no AI) plays."""
    humans, bots = set(), set()
    for name, pairs in sections(script):
        if name.startswith('player') and pairs.get('spectator') == '0' and 'team' in pairs:
            humans.add(int(pairs['team']))
        elif name.startswith('ai') and 'team' in pairs:
            bots.add(int(pairs['team']))
    return humans - bots


def income_at(samples, minute):
    """Metal per second around a minute of the game; None when the game was over before it."""
    last = minute * 60 * GAME_SPEED
    first = last - INCOME_SECONDS * GAME_SPEED
    before = [sample for sample in samples if sample[0] <= first]
    until = [sample for sample in samples if sample[0] <= last]
    if not before or not until or until[-1][0] < last - 20 * GAME_SPEED or until[-1][0] <= before[-1][0]:
        return None
    return (until[-1][1] - before[-1][1]) / ((until[-1][0] - before[-1][0]) / GAME_SPEED)


def replay_incomes(path):
    """(setup key, {minute: [income per human team]}) or None for a file that is no finished replay."""
    try:
        script, teams = read_replay(path)
    except (OSError, EOFError, ValueError, struct.error):
        return None
    incomes = {minute: [] for minute in MINUTES}
    for team in human_teams(script):
        if team < len(teams):
            for minute in MINUTES:
                income = income_at(teams[team], minute)
                if income is not None:
                    incomes[minute].append(income)
    return setup_key(script), incomes


def top(values):
    """What the best team in ten reached. The very best is often a gift or a reclaimed wreck field."""
    ranked = sorted(values)
    return ranked[min(len(ranked) - 1, int(len(ranked) * 0.9))]


def lua_table(setups):
    lines = ['-- Written by scripts/eco_replay_stats.py. Metal income per second that players reached in past games,',
             '-- by game setup and minute: { top = the best team in ten, median, teams }.', 'return {']
    for key in sorted(setups):
        minutes = ', '.join('[%d] = { top = %.1f, median = %.1f, teams = %d }' % (minute, top(values), statistics.median(values), len(values))
                            for minute, values in sorted(setups[key].items()) if values)
        if minutes:
            lines.append('\t[%s] = { %s },' % ('"' + key.replace('\\', '\\\\').replace('"', '\\"') + '"', minutes))
    lines.append('}')
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--demos', default=os.path.join(os.environ.get('LOCALAPPDATA', ''), 'modlobby', 'data', 'demos'))
    parser.add_argument('--out', default=os.path.join(os.path.dirname(__file__), '..', 'Widgets', 'gui_eco_build_orders', 'data', 'replays.lua'))
    parser.add_argument('--jobs', type=int, default=4)
    arguments = parser.parse_args()
    paths = sorted(os.path.join(arguments.demos, name) for name in os.listdir(arguments.demos) if name.endswith('.sdfz'))
    setups, read = {}, 0
    with Pool(arguments.jobs) as pool:
        for result in pool.imap_unordered(replay_incomes, paths, chunksize=8):
            if result:
                read += 1
                key, incomes = result
                for minute, values in incomes.items():
                    setups.setdefault(key, {}).setdefault(minute, []).extend(values)
    os.makedirs(os.path.dirname(arguments.out), exist_ok=True)
    with open(arguments.out, 'w', encoding='utf-8', newline='\n') as out:
        out.write(lua_table(setups))
    print('%d of %d replays read, %d setups -> %s' % (read, len(paths), len(setups), os.path.normpath(arguments.out)))


if __name__ == '__main__':
    sys.exit(main())
