"""Expected rendered poses. Each ID names one screenshot at each scale and appearance."""
from itertools import combinations, product

PANES = {
    'general': 'General', 'accounts': 'Accounts', 'menuBar': 'Menu Bar', 'pace': 'Pace',
    'appearance': 'Popover', 'notifications': 'Notifications', 'warmUp': 'Warm-Up',
    'expiringResets': 'Expiring Resets', 'apiSpend': 'API Spend', 'about': 'About',
}
STATUS_TUNING = (
    (100, 110, 120, 130, 140, 150, 160),
    ('small', 'medium', 'large', 'xl'),
    ('regular', 'semibold', 'bold'),
    (0, 1), (0, 1),
    (1, 1.25, 1.5, 2, 2.5),
    (0.60, 0.70, 0.75, 0.80, 0.85),
)


def target(*, fit=None, inside=None, pick=None, count=None, **match):
    result = {'match': match}
    if fit is not None:
        result['fit'] = fit
    if inside is not None:
        result['inside'] = inside
    if pick is not None:
        result['pick'] = pick
    if count is not None:
        result['count'] = count
    return result


def pose(name, scenario, window, *args, targets=None, width=None, step=0, actions=(), rules=()):
    launch = ['--scenario', scenario, *args]
    if step:
        launch.extend(['--width-step', str(step)])
    return {
        'id': name, 'launch': launch, 'window': window, 'width': width, 'widthStep': step,
        'targets': targets or {'panel': target(role='AXWindow')}, 'actions': actions, 'rules': rules,
    }


def settings(name, pane, scenario, *args, minimum=False, step=0, actions=(), targets=None, rules=(),
             window='settings'):
    launch = ['--pane', pane, *args]
    if minimum:
        launch.append('--minimum-settings-size')
    return pose(name, scenario, window, *launch, width=720 if minimum else 800, step=step,
                targets=targets, actions=actions, rules=rules)


def ledger(name, situation=None, *args, targets=None, width=None, step=0, actions=(), rules=(),
           window='popover'):
    if targets is None:
        targets = {'viewport': target(id='popover.cards'), 'quit': target(id='popover.footer.quit')}
    return pose(name, situation or name, window, '--popover', *args, targets=targets, width=width,
                step=step, actions=actions, rules=rules)


def meter_targets(identity='Personal', elided_name=None):
    name_fit = {'size': 13, 'weight': 'semibold'}
    if elided_name:
        name_fit.update(compact=elided_name, reveal='hover and accessibility')
    return {
        'meter-table.account-heading': target(title='Account', role='AXStaticText',
                                              fit={'size': 11, 'weight': 'semibold'}),
        'meter-table.limit-heading': target(title='Limit', role='AXStaticText'),
        'meter-table.first-name': target(title=identity, role='AXStaticText', pick=0,
                                         fit=name_fit),
        'meter-table.first-limit': target(titlePrefix=f'Limit for {identity}, ', role='AXMenuButton', pick=0,
                                          fit={'fullAfter': ', ', 'compact': 'Runs out first', 'size': 11,
                                               'reservedWidth': 12, 'inkThreshold': 50, 'plainMenuLabel': True,
                                               'reveal': 'hover and accessibility'}),
    }


METER_COLUMN_RULE = {
    'id': 'Menu Bar Account and Limit column gap and alignment',
    'kind': 'tableColumnPair',
    'minimum': 8,
    'targets': ['meter-table.account-heading', 'meter-table.limit-heading',
                'meter-table.first-name', 'meter-table.first-limit'],
}

INLINE_METER_TARGETS = {
    'meter-table.label-heading': target(title='Label', role='AXStaticText', pick=0),
    'meter-table.first-chip': target(id='pds.table.chip', pick=0),
    **{f'meter-table.grip-{i}': target(id='line.3.horizontal', pick=i) for i in range(2)},
    **{f'meter-table.label-{i}': target(titlePrefix='Menu bar label for ', role='AXTextField', pick=i)
       for i in range(2)},
}

INLINE_METER_RULES = [
    {**METER_COLUMN_RULE, 'targets': [*METER_COLUMN_RULE['targets'], 'meter-table.first-chip']},
    {'id': 'Menu Bar Label column and 40 pt row pitch', 'kind': 'inlineTableRows', 'pitch': 40,
     'targets': ['meter-table.label-heading', 'meter-table.grip-0', 'meter-table.grip-1',
                 'meter-table.label-0', 'meter-table.label-1']},
]


def ledger_solo():
    card = {'id': 'popover.card.copilot#0'}
    return ledger('ledger-name-only', 'ledger-solo', width=384, targets={
        'copilot.card': target(**card),
        'copilot.heading': target(id='pds.card.title', inside=card,
                                  fit={'full': 'Copilot', 'size': 11, 'weight': 'semibold', 'inkThreshold': 54}),
        'copilot.mark': target(id='ledger.providerMark', inside=card),
        'copilot.main': target(id='ledger.account.identity', title='Main', inside=card,
                               fit={'size': 13, 'weight': 'semibold'}),
        'popover.panel': target(role='AXWindow'),
        'popover.viewport': target(id='popover.cards'),
    }, rules=[
        {'id': 'copilot optical inset', 'kind': 'opticalInsets', 'inset': 12,
         'targets': ['copilot.card', 'copilot.heading', 'copilot.main', 'copilot.mark']},
        {'id': 'popover viewport rails', 'kind': 'equalGaps',
         'targets': ['popover.panel', 'popover.viewport']},
    ])


def live_tuning():
    """Greedily cover every pair of tuning choices from the valid Cartesian product."""
    indices = list(combinations(range(len(STATUS_TUNING)), 2))
    candidates = list(product(*STATUS_TUNING))
    pairs = [{(i, j, values[i], values[j]) for i, j in indices} for values in candidates]
    uncovered = set().union(*pairs)
    while uncovered:
        index = max(range(len(pairs)), key=lambda i: len(pairs[i] & uncovered))
        uncovered -= pairs[index]
        yield candidates[index]


def status(name, scenario, *flags, spoken=None):
    artwork = target(role='AXImage', titleContains=spoken) if spoken else target(role='AXImage')
    return pose(name, scenario, 'status', '--status-item', *flags,
                targets={'status.artwork': artwork},
                rules=[{'id': 'status artwork paints', 'kind': 'paintPresent', 'targets': ['status.artwork']}])


def fixtures():
    yield ledger_solo()
    yield ledger('ledger-account-rhythm', 'ledger-card-insets', '--ledger-geometry', '--summary-slots', 'off', 'off',
                 width=384, rules=[{'id': 'inline and grouped card rhythm', 'kind': 'ledgerRhythm',
                                   'fixture': 'ledger-card-insets', 'targets': ['viewport']}])
    yield ledger('ledger-chrome', 'ledger-solo', '--ledger-geometry', '--summary-slots', 'off', 'off',
                 width=384, window='popover-edge', targets={
        'panel': target(role='AXWindow'), 'viewport': target(id='popover.cards'),
        'card': target(id='popover.card.copilot#0'),
        'freshness': target(id='popover.footer.status', fit={'full': 'Updated 2 minutes ago', 'compact': 'Updated 2m ago',
                                                            'size': 11}),
        'refresh': target(id='popover.footer.refresh'),
        'settings': target(id='popover.footer.settings'),
        'quit': target(id='popover.footer.quit'),
    }, rules=[
        {'id': 'painted Ledger footer insets', 'kind': 'footerInsets',
         'targets': ['panel', 'viewport', 'card', 'refresh', 'settings']},
    ])
    for name, scenario, flags in [
        ('ledger-inline-and-group', 'ledger-rhythm', ()),
        ('ledger-mixed-help-and-actions', 'ledger-single-detail', ()),
        ('ledger-connected', 'banked-connected', ()),
        ('ledger-banked-columns', 'banked-columns', ()),
        ('ledger-remembered', 'remembered', ()),
        ('ledger-retained-sign-out', 'grok-sign-in-again', ()),
        ('ledger-hidden-fable', 'popover-windows', ('--popover-hidden-windows', 'fable')),
        ('ledger-hidden-all', 'popover-windows', ('--popover-hidden-windows', 'claude')),
        ('ledger-hidden-codex', 'popover-windows', ('--popover-hidden-windows', 'codex-main')),
        ('ledger-partial', 'window-unavailable', ()),
        ('ledger-capability', 'capability-failure', ()),
        ('ledger-setup', 'popover-setup', ()),
        ('ledger-sign-in', 'sign-in', ()),
        ('ledger-loading-wait', 'loading', ()),
        ('ledger-no-reading', 'copilot-no-reading', ()),
        ('ledger-no-go', 'opencode-no-go', ()),
        ('ledger-opencode-limited', 'opencode-limited', ()),
        ('ledger-opencode-update', 'opencode-update', ()),
        ('ledger-spend-states', 'spend-states', ()),
        ('ledger-spend-retained', 'spend-retained', ()),
        ('ledger-all-providers', 'six-providers', ()),
        ('ledger-empty', 'empty', ()),
        ('ledger-long-columns', 'multi-20', ()),
        ('ledger-long-scroll', 'multi-20', ('--short-popover', '--long-lists', 'scroll')),
        ('ledger-long-identities', 'banked-names', ('--stress-identities',)),
        ('standard', 'multi-20', ('--account-layout', 'standard')),
        ('compact', 'multi-20', ('--account-layout', 'compact')),
    ]:
        markers = {
            'ledger-empty': target(title='No accounts to show', fit={'size': 13}),
            'ledger-hidden-all': target(title='Limits hidden', fit={'size': 11}),
            'ledger-capability': target(id='ledger.capabilityRecovery'),
            'ledger-retained-sign-out': target(id='ledger.account.helpLine', titlePrefix='Sign in again'),
            'ledger-inline-and-group': target(id='ledger.account.limitRule'),
            'ledger-spend-states': target(id='ledger.spend.row'),
            'ledger-spend-retained': target(id='ledger.spend.row'),
        }
        targets = {'variant': markers[name], 'viewport': target(id='popover.cards')} if name in markers else None
        yield ledger(name, scenario, *flags, targets=targets)
    yield ledger('ledger-chip-centering', targets={
        'grok.reset': target(id='ledger.account.inlineReading',
                             title='Period, 75 percent left, resets in 16 days and 5 hours',
                             inside={'id': 'popover.card.grok#0'}),
    })
    for variant in ('merged', 'separate'):
        scene = f'x-subscription-{variant}'
        card = {'id': 'popover.card.grok#0'}
        account_count = 1 if variant == 'merged' else 2
        account_label = '1 account' if variant == 'merged' else '2 accounts'
        targets = {
            'x-subscription.card': target(**card, count=1),
            'x-subscription.title': target(id='pds.card.title', title=f'X Subscription, {account_label}', inside=card,
                                           fit={'full': 'X Subscription', 'size': 11, 'weight': 'semibold'}),
            'x-subscription.accounts': target(id='ledger.account.identity', inside=card, count=account_count),
            'x-subscription.pace-heading': target(title='Pace', role='AXStaticText', inside=card),
            'x-subscription.reset': target(id='ledger.account.inlineReading',
                                           title='Period, 75 percent left, resets in 16 days and 5 hours', inside=card),
            'main': (target(id='ledger.account.identity', titlePrefix='Main,', inside=card) if variant == 'merged'
                     else target(id='ledger.account.name', title='Personal', inside=card)),
        }
        if variant == 'separate':
            targets['work'] = target(id='ledger.account.name', title='Work', inside=card)
            targets['x-subscription.work-reset'] = target(id='ledger.account.inlineReading',
                                                         title='Period, 52 percent left, resets in 3 hours and 15 minutes',
                                                         inside=card)
        rules = ([{'id': 'separate X Subscription account rhythm', 'kind': 'ledgerRhythm',
                   'fixture': scene, 'targets': ['x-subscription.card']}] if variant == 'separate' else [])
        flags = ('--ledger-geometry',) if variant == 'separate' else ()
        yield ledger(f'ledger-{scene}', scene, *flags, targets=targets, rules=rules)
        yield settings(f'accounts-{scene}', 'accounts', scene, targets={
            'x-subscription.title': target(title=f'X Subscription, {account_label}', count=1),
            'x-subscription.switch': target(id='accounts.X Subscription', title='X Subscription', count=1),
            'x-subscription.accounts': target(id='accounts.trackedRow', count=account_count),
            'x-subscription.grok-source': target(id='accounts.row.source', title='Grok Build CLI', count=1),
            'x-subscription.agent-source': target(id='accounts.row.source', title='Agent CLI', count=1),
        })
        yield status(f'status-{scene}', scene, spoken='X Subscription')
        menu_resets = {
            'x-subscription.reset': target(title='resets in 16 days and 5 hours', role='AXStaticText', count=1),
        }
        if variant == 'separate':
            menu_resets['x-subscription.work-reset'] = target(title='resets in 3 hours and 15 minutes',
                                                             role='AXStaticText', count=1)
        yield settings(f'menu-bar-{scene}', 'menuBar', scene, targets=menu_resets)
    scene = 'x-subscription-siblings'
    card = {'id': 'popover.card.grok#0'}
    yield ledger(f'ledger-{scene}', scene, '--summary-slots', 'off', 'off', targets={
        'x-subscription.title': target(id='pds.card.title', title='X Subscription, 1 account', inside=card,
                                       fit={'full': 'X Subscription', 'size': 11, 'weight': 'semibold'}),
        'x-subscription.mark': target(id='ledger.providerMark', inside=card),
        'claude.mark': target(id='ledger.providerMark', inside={'id': 'popover.card.claude#0'}),
        'codex.mark': target(id='ledger.providerMark', inside={'id': 'popover.card.codex#0'}),
    })
    yield settings(f'accounts-{scene}', 'accounts', scene, targets={
        'x-subscription.title': target(title='X Subscription, 1 account', count=1),
        'x-subscription.switch': target(id='accounts.X Subscription', title='X Subscription', count=1),
    })
    yield settings(f'menu-bar-{scene}', 'menuBar', scene)
    yield status(f'status-{scene}', scene, spoken='X Subscription weekly')
    for scene in ('spend-states', 'spend-retained', 'six-providers', 'multi-20'):
        yield ledger(f'ledger-{scene}-bottom', scene, actions=[('ax', 'scroll', 'popover.cards', 'bottom')])
    for summary in ('tightest', 'nextReset', 'apiSpend', 'off'):
        scene = 'spend-states' if summary == 'apiSpend' else 'ledger-groups'
        targets = ({'summary': target(id='ledger.summary'), 'viewport': target(id='popover.cards')}
                   if summary != 'off' else None)
        yield ledger(f'ledger-summary-{summary}', scene, '--summary-slots', summary, 'off', targets=targets)
    for width, scene in [(384, 'ledger-solo'), (750, 'multi-20')]:
        for step in (-1, 0, 1):
            flags = ['--popover-width', str(width)] if step else []
            yield ledger(f'ledger-width-{width}-{step:+d}', scene, *flags, width=width, step=step)
    # Positions are local to the panel. The fixture receives events without moving
    # the user's mouse. The drag is held until the fixture process tears down.
    yield ledger('ledger-lifted', 'multi-2', '--provider-reorder',
                 actions=[('mouse', 'down', '40', '28'), ('mouse', 'drag', '80', '100')])
    for scenario in ('banked-resets', 'folder-banked-resets', 't3-banked-resets'):
        yield ledger(f'{scenario}-confirmation', scenario, '--use-reset', window='reset-confirmation',
                     actions=[('ax', 'press', 'ledger.bankedResets', '--window', 'popover')],
                     targets={'confirm': target(id='ledger.resetConfirm', fit={'size': 13}),
                              'cancel': target(id='ledger.resetCancel', fit={'size': 13})})
    reset = [('ax', 'press', 'ledger.bankedResets'), ('ax', 'press', 'ledger.resetConfirm')]
    yield ledger('ledger-reset-in-progress', 'banked-resets', '--reset-pending', actions=reset,
                 targets={'spinner': target(id='ledger.bankedResets', value='Using a reset…', enabled=False)})
    yield ledger('ledger-reset-feedback', 'banked-resets', '--use-reset',
                 actions=[*reset, ('wait', '4')], targets={'feedback': target(id='ledger.resetError')})
    yield ledger('ledger-hover-tip', 'opencode-limited', '--tip-prefix', 'Rolling 5-hour window')

    for pane, title in PANES.items():
        for minimum, key, position in product((False, True), (False, True), ('top', 'bottom')):
            width = 720 if minimum else 800
            flags = ['--key'] if key else []
            if pane == 'menuBar':
                flags.extend(['--labels', 'one'])
            targets = {'pane-scroll': target(id='settings.scroll'), 'sidebar-selection': target(id=f'pane.{pane}')}
            if pane == 'general':
                targets.update({
                    'launch-at-login': target(title='Open at login'),
                    'automatic-checks': target(title='Automatically check for updates'),
                    'automatic-downloads': target(title='Download and install updates automatically'),
                    'manual-check': target(title='Check for Updates…', role='AXButton'),
                })
            if pane == 'accounts' and position == 'bottom':
                targets['refresh-interval'] = target(id='accounts.refreshInterval', role='AXTextField')
            if pane == 'pace':
                if position == 'top':
                    targets['reading-a-meter'] = target(title='Reading a meter', role='AXHeading')
                else:
                    targets['reset-pace-colors'] = target(id='pace.restorePaceColors', role='AXButton')
            if pane == 'appearance':
                if position == 'top':
                    targets['preview'] = target(title='Preview', role='AXHeading')
                else:
                    targets['account-display'] = target(title='Account display', role='AXHeading')
            if position == 'top':
                targets['pane-heading'] = target(id='settings.paneTitle', title=title, role='AXHeading')
                if pane == 'menuBar':
                    targets.update(meter_targets())
            rules = []
            if pane == 'menuBar' and position == 'top':
                if minimum:
                    rules.append(METER_COLUMN_RULE)
                else:
                    targets.update(INLINE_METER_TARGETS)
                    rules.extend(INLINE_METER_RULES)
            if pane == 'about' and position == 'top':
                targets.update({
                    'credits.heading': target(title='Credits and license', role='AXHeading'),
                    'credits.first-row': target(title='Made by Nikolai Fateev.', role='AXStaticText'),
                    'about.first-divider': target(id='pds.divider', pick=0),
                    'about.description': target(titlePrefix='AI usage limits + API spend', role='AXStaticText'),
                })
                rules.extend([
                    {'id': 'credits leading rail', 'kind': 'leadingRail',
                     'targets': ['credits.heading', 'credits.first-row']},
                    {'id': 'about divider clearance', 'kind': 'dividerClearance', 'minimum': 8,
                     'targets': ['about.first-divider', 'about.description']},
                ])
            actions = [('ax', 'scroll', 'settings.scroll', 'bottom')] if position == 'bottom' and pane != 'general' else []
            yield settings(f'settings-{pane}-{width}-{"key" if key else "normal"}-{position}',
                           pane, 'multi-20', *flags, minimum=minimum, actions=actions, targets=targets, rules=rules)
    for minimum, step in product((True, False), (-1, 1)):
        width = 720 if minimum else 800
        yield settings(f'settings-menuBar-{width}-{step:+d}', 'menuBar', 'multi-20', '--labels', 'one',
                       minimum=minimum, step=step,
                       targets=meter_targets() if minimum else {**meter_targets(), **INLINE_METER_TARGETS},
                       rules=[METER_COLUMN_RULE] if minimum else INLINE_METER_RULES)
    for labels in ('off', 'numbers', 'wide'):
        yield settings(f'settings-menuBar-labels-{labels}', 'menuBar', 'menubar', '--labels', labels, minimum=True,
                       targets={**meter_targets('Claude account 1'),
                                **({'saved-label': target(role='AXTextField', value='WWWWWWWW', pick=0,
                                                          fit={'size': 10, 'weight': 'semibold',
                                                               'reservedWidth': 6, 'nativeEditor': True, 'reveal': 'editor'})}
                                   if labels == 'wide' else {})}, rules=[METER_COLUMN_RULE])
    yield settings('settings-menuBar-typical-name', 'menuBar', 'multi-2', '--menu-bar-account-name', 'typical',
                   targets={**meter_targets('Claude account 1'), **INLINE_METER_TARGETS}, rules=INLINE_METER_RULES)
    yield settings('settings-menuBar-long-name', 'menuBar', 'multi-2', '--menu-bar-account-name', 'long', minimum=True,
                   targets={**meter_targets('Personal workspace', elided_name='Personal works…'),
                            'meter-table.label-heading': target(title='Label', role='AXStaticText', count=0)},
                   rules=[METER_COLUMN_RULE])
    scroll_bottom = ('ax', 'scroll', 'settings.scroll', 'bottom')
    for expanded in (False, True):
        actions = [scroll_bottom]
        if expanded:
            actions.extend([('ax', 'press', 'menuBar.advanced'), scroll_bottom])
        yield settings(f'settings-menuBar-style-{"expanded" if expanded else "collapsed"}', 'menuBar',
                       'multi-20', '--labels', 'one', actions=actions,
                       targets={
                           'style': target(title='Style', role='AXHeading'),
                           'percentage': target(title='Show percentage next to each icon', role='AXStaticText'),
                           'label-size': target(title='Label size', role='AXStaticText', count=int(expanded)),
                           'pace-tick': target(title='Show pace tick', role='AXStaticText', count=int(expanded)),
                       })
    yield settings('settings-accounts-long', 'accounts', 'menubar', '--stress-identities', minimum=True)
    antigravity_source = {
        'source': target(id='accounts.row.source', title='T3 Code', count=1),
        'profile-path': target(id='accounts.row.path', count=0),
    }
    yield settings('settings-accounts-antigravity-t3-live', 'accounts', 'antigravity-t3-live',
                   minimum=True, targets={
                       **antigravity_source,
                       'recovery': target(role='AXButton', titlePrefix='Open T3 Code', count=0),
                   })
    yield settings('settings-accounts-antigravity-t3-unverified', 'accounts', 'sign-in-t3',
                   minimum=True, targets={
                       **antigravity_source,
                       'status': target(titlePrefix='Couldn’t verify Antigravity sign-in'),
                       'open-t3': target(role='AXButton', titlePrefix='Open T3 Code'),
                       'check-now': target(role='AXButton', titlePrefix='Check Now'),
                   })
    yield settings('settings-reminder-editor', 'notifications', 'multi-20', '--reminders-enabled',
                   '--reminders-expanded', minimum=True, actions=[('ax', 'scroll', 'settings.scroll', '0.5')],
                   targets={'threshold-heading': target(title='Percent left')})
    yield settings('settings-notification-checklist', 'notifications', 'menubar', '--stress-identities',
                   minimum=True, window='settings-confirmation',
                   actions=[('ax', 'press', 'notifications.accounts', '--window', 'settings')],
                   targets={'checklist': target(role='AXPopover'),
                            'checklist.long-account': target(role='AXCheckBox', titlePrefix='ChatGPT (مختبر',
                                                             fit={'size': 13, 'checkboxLabel': True},
                                                             inside={'role': 'AXPopover'})})
    yield settings('settings-warm-up-hours', 'warmUp', 'menubar', '--twelve-hour', minimum=True,
                   actions=[('ax', 'press', 'Warm up idle limits'), ('ax', 'press', 'Set hours')])
    limits_columns = ('account', 'limit', 'visibility')
    for minimum in (False, True):
        width = 720 if minimum else 800
        yield settings(f'settings-popover-limits-table-{width}', 'appearance', 'popover-windows',
                       minimum=minimum, actions=[('ax', 'scroll', 'settings.scroll', '0.35')],
                       targets={
                           **{column: target(id=f'pds.table.column.{column}', count=1) for column in limits_columns},
                           **{f'cell.{column}': target(id=f'pds.table.column.cell.{column}') for column in limits_columns},
                       }, rules=[{'id': 'Popover Limits table rails', 'kind': 'providerTableRails', 'minimumCards': 1,
                                  'cardID': 'popoverSettings.windows',
                                  'inset': 12, 'targets': limits_columns,
                                  'cells': {f'cell.{column}': (column, column) for column in limits_columns}}])
    warm_up_columns = ('account', 'limit', 'weekly', 'attempt')
    yield settings('settings-warm-up-tables', 'warmUp', 'menubar',
                   actions=[('ax', 'press', 'Warm up idle limits')],
                   targets={
                       **{column: target(id=f'pds.table.column.{column}', count=3) for column in warm_up_columns},
                       'unavailable': target(id='pds.cell.unavailable', count=3),
                   }, rules=[{'id': 'Warm-Up provider table rails', 'kind': 'providerTableRails',
                              'inset': 12, 'targets': warm_up_columns}])
    yield settings('settings-expiring-resets-enabled', 'expiringResets', 'banked-resets', minimum=True,
                   actions=[('ax', 'press', 'Use resets before they expire')])
    yield settings('settings-expiring-resets-paused', 'expiringResets', 'banked-resets', '--paused-controls', minimum=True)
    expiry_columns = ('account', 'expires', 'remaining')
    yield settings('settings-expiring-resets-tables', 'expiringResets', 'expiring-resets-stale', minimum=True,
                   targets={
                       **{column: target(id=f'pds.table.column.{column}') for column in expiry_columns},
                       **{f'cell.{column}': target(id=f'pds.table.column.cell.{column}', count=count)
                          for column, count in [('account', 3), ('expires', 2), ('remaining', 2), ('availability', 1)]},
                   }, rules=[{'id': 'Expiring Resets table rails', 'kind': 'providerTableRails', 'minimumCards': 1,
                              'inset': 12, 'targets': expiry_columns,
                              'cells': {**{f'cell.{column}': (column, column) for column in expiry_columns},
                                        'cell.availability': ('expires', 'remaining')}}])
    yield settings('settings-spend-saved', 'apiSpend', 'spend-states', minimum=True)
    for name, action, marker in [
        ('source-sheet', 'Add ChatGPT source', 'accounts.codex.sourceDone'),
        ('merged-source-details', 'accounts.codex.mergedSources', 'accounts.codex.detailDone'),
    ]:
        yield settings(f'settings-{name}', 'accounts', 'menubar', '--real-shape', minimum=True,
                       window='settings-confirmation', actions=[('ax', 'press', action, '--window', 'settings')],
                       targets={'dialog': target(id=marker)})
    yield settings('settings-native-reset-alert', 'accounts', 'menubar', '--built-in-reset-alert',
                   window='settings-confirmation', targets={'alert': target(role='AXSheet')})
    for mode in ('running', 'closed'):
        yield pose(f'import-{mode}', 'single-account', 'import', '--import-notice', mode,
                   targets={'action': target(title='Keep Both' if mode == 'running' else 'OK',
                                             role='AXButton', fit={})})
    for name, scenario, extra in [
        ('empty', 'empty', ('--meter-count', '0')),
        ('single', 'menubar', ('--meter-count', '1')),
        ('many-off', 'menubar', ('--labels', 'off')),
        ('many-all', 'menubar', ('--labels', 'numbers')),
        ('many-mixed', 'menubar', ('--labels', 'one')),
        ('widest', 'multi-2', ('--labels', 'wide')),
        ('past-reading', 'remembered', ()),
        ('signed-out', 'grok-sign-in-again', ()),
        ('compact', 'menubar', ('--meter-style', 'micro.chip.event')),
    ]:
        yield status(f'status-{name}', scenario, *extra)
    for name, action in [('compact', 'Fit only the compact meter'), ('fallback', 'Hide all meters')]:
        yield pose(f'status-overflow-{name}', 'menubar', 'status', '--pane', 'menuBar', '--menu-bar-overflow',
                   actions=[('ax', 'press', action), ('wait', '2')],
                   targets={'status.artwork': target(role='AXImage', pick=0)},
                   rules=[{'id': 'status fallback paints', 'kind': 'paintPresent', 'targets': ['status.artwork']}])
    limit = ('ax', 'press', 'Limit room', '--window', 'status')
    exact_fit = ('ax', 'press', 'Restore exact fit', '--window', 'status')
    toggle = ('ax', 'press', 'Show percentage next to each icon', '--window', 'settings')
    style = ('ax', 'scroll', 'settings.scroll', 'bottom', '--window', 'settings')
    for count, size, labels in [(1, 100, 'numbers'), (3, 160, 'off'), (6, 130, 'numbers')]:
        for enabled in (True, False):
            state = 'visible' if enabled else 'off'
            yield pose(f'status-percentages-{count}-{state}', 'menubar', 'status', '--pane', 'menuBar',
                       '--six-meter-strip', '--meter-count', str(count), '--labels', labels,
                       '--meter-tuning', f'{size},medium,semibold,0,1,1.25,0.70',
                       actions=[style, toggle] if enabled else [style, toggle, toggle],
                       targets={'status.artwork': target(role='AXImage', titlePrefix='Claude weekly')},
                       rules=[{'id': 'chosen meters paint', 'kind': 'paintPresent', 'targets': ['status.artwork']},
                              {'id': 'percentage artwork width', 'kind': 'widthRange', 'targets': ['status.artwork'],
                               **({'minimum': {1: 50, 3: 200, 6: 300}[count]} if enabled
                                  else {'maximum': {1: 40, 3: 150, 6: 240}[count]})}])
    six = ('--pane', 'menuBar', '--six-meter-strip', '--labels', 'numbers',
           '--meter-tuning', '130,medium,semibold,1,1,1.25,0.70')
    limited = [limit, ('wait', '2')]
    recovered = [*limited, exact_fit, ('wait', '3')]
    for state, actions in [('limited', limited), ('recovered', recovered)]:
        is_limited = state == 'limited'
        yield pose(f'status-six-meters-{state}', 'menubar', 'status', *six, actions=actions,
                   targets={'status.artwork': target(
                       role='AXImage', titlePrefix='Claude weekly, 25 percent left, using very fast, resets in 3 days. ChatGPT 100 weekly')},
                   rules=[{'id': 'chosen meters still paint', 'kind': 'paintPresent', 'targets': ['status.artwork']},
                          {'id': 'percentage artwork width', 'kind': 'widthRange', 'targets': ['status.artwork'],
                           **({'maximum': 240} if is_limited else {'minimum': 300})}])
        yield pose(f'settings-menuBar-percentages-{state}', 'menubar', 'settings', *six, actions=actions,
                   targets={'limited space': target(role='AXStaticText', title='Percentages hidden · limited space',
                                                   count=int(is_limited)),
                            **({} if is_limited else {'full strip': target(role='AXStaticText',
                                                                         titlePrefix='6 meters · ')})})
    for look in ('weekly', 'banked', 'signed-out', 'queued', 'fallback', 'reference'):
        window = 'comparison' if look == 'reference' else 'callout'
        fit = {'size': 12}
        if look in {'weekly', 'queued', 'fallback', 'reference'}:
            fit['compact'] = 'Weekly runs out in about 1d 22h'
        if look == 'fallback':
            fit.update(compact='Claude (Claude account 1): Weekly runs out in about 1d 22h', singleLine=False)
        yield pose(f'callout-{look}', 'menubar', window, '--callout', look,
                   targets={'notice': target(id='callout.content', fit=fit)})
    for index, tuning in enumerate(live_tuning(), start=1):
        yield status(f'status-pairwise-{index:02d}', 'menubar',
                     '--meter-tuning', ','.join(map(str, tuning)), '--labels', 'one')


def manifest():
    cases = list(fixtures())
    ids = [case['id'] for case in cases]
    if len(set(ids)) != len(ids):
        raise ValueError('Duplicate fixture ID')
    if {case['id'].split('-')[1] for case in cases if case['id'].endswith('normal-top')} != set(PANES):
        raise ValueError('Missing Settings pane')
    return cases
