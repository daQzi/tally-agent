using System;
using System.Collections.Generic;
using System.Linq;

namespace DingPin.Windows.Services;

public enum CapsuleWormPatrolPace
{
    Off = 0,
    Calm = 1,
    Playful = 2,
    Continuous = 3
}

public sealed class CapsuleWormConfig
{
    public CapsuleWormPatrolPace PatrolPace { get; set; } = CapsuleWormPatrolPace.Calm;
    public CapsuleWormTrackMode TrackMode { get; set; } = CapsuleWormTrackMode.ThreeEdgeArch;
    public bool EatWatchedAppsEnabled { get; set; } = true;
    public bool AlertDashEnabled { get; set; } = true;
    public int MiniGameHighScore { get; set; }
    public int LifetimeEatenCount { get; set; }
}

public enum WormPhase
{
    Resting,
    Peeking,
    Crawling,
    Stalking,
    Chomping,
    Digesting,
    Pooping,
    HappyWiggle,
    AlertDash,
    SnakeGame,
    Stunned
}

public enum WormMood
{
    Idle,
    Peeking,
    Crawling,
    Stalking,
    Chomping,
    Digesting,
    Happy,
    AlertDash,
    Stunned,
    PausedHover
}

public enum WormAppReactionKind
{
    None,
    Approaching,
    BeingEaten,
    InsideBelly,
    PoppingOut
}

public readonly record struct WormAppReaction(
    WormAppReactionKind Kind,
    double IntensityOrProgress = 0,
    WormPoint MouthOrFromPoint = default,
    WormPoint TargetPoint = default
)
{
    public static WormAppReaction None => new(WormAppReactionKind.None);
    public static WormAppReaction Approaching(double intensity) => new(WormAppReactionKind.Approaching, intensity);
    public static WormAppReaction BeingEaten(double progress, WormPoint mouth) => new(WormAppReactionKind.BeingEaten, progress, mouth);
    public static WormAppReaction InsideBelly => new(WormAppReactionKind.InsideBelly);
    public static WormAppReaction PoppingOut(double progress, WormPoint from, WormPoint to) => new(WormAppReactionKind.PoppingOut, progress, from, to);
}

public sealed record WormAppTarget(
    string Id,
    string Title,
    WormRect ScreenRect,
    bool HasUnreadAlert = false,
    bool IsAnalyzing = false
);

public readonly record struct WormSegmentPose(
    int Index,
    WormPoint Center,
    double Radius,
    WormVector Tangent,
    WormVector InwardNormal,
    CapsulePerimeterEdge Edge,
    double LegPhase,
    string? BellyPinId,
    double BellyBulge
);

public enum WormParticleKind
{
    Sparkle,
    Puff,
    Heart,
    Crumb,
    AlertRing
}

public readonly record struct WormParticle(
    ulong Id,
    WormParticleKind Kind,
    WormPoint Position,
    double Size,
    double Opacity,
    double Rotation
);

public enum WormFoodKind
{
    Star,
    Treat,
    Hazard
}

public readonly record struct WormFoodItem(
    ulong Id,
    WormFoodKind Kind,
    double TrackS,
    WormPoint ScreenPoint,
    WormVector InwardNormal,
    double PulsePhase
);

public readonly record struct WormPoppingIcon(
    string Id,
    WormPoint CurrentPoint,
    double Progress,
    double Scale,
    double RotationDegrees
);

public sealed record WormMiniGameSnapshot(
    int Score,
    int HighScore,
    int Combo,
    int GrowthCount,
    IReadOnlyList<WormFoodItem> Foods,
    string? SuperFruitPinId,
    WormRect HudScreenFrame
);

public sealed record CapsuleWormRenderFrame(
    WormPhase Phase,
    WormMood Mood,
    bool IsActive,
    bool IsSnakeGame,
    double HeadS,
    double Direction,
    CapsulePerimeterEdge HeadEdge,
    WormPoint HeadPoint,
    WormVector GazeVector,
    double MouthOpen,
    IReadOnlyList<WormSegmentPose> Segments,
    IReadOnlyList<WormPoppingIcon> PoppingIcons,
    IReadOnlyList<WormParticle> Particles,
    IReadOnlyDictionary<string, WormAppReaction> AppReactions,
    WormMiniGameSnapshot? MiniGame,
    WormRect WormHitRect,
    WormRect PanelScreenFrame,
    bool NeedsHighFrameRate,
    WormPoint? SettledAnchorPoint
);

public readonly record struct WormStepInput(
    WormPoint? PointerScreenPoint = null,
    bool IsPointerHoveringWorm = false,
    bool IsPointerHoveringRack = false,
    bool IsTurboPressed = false,
    double BaseBodyRadius = 11.5
);

public struct SplitMix64Random
{
    private ulong _state;

    public SplitMix64Random(ulong? seed = null)
    {
        var raw = seed ?? unchecked((ulong)DateTime.UtcNow.Ticks ^ 0x517CC1B727220A95UL);
        _state = raw == 0 ? 0x9E3779B97F4A7C15UL : raw;
    }

    public ulong NextUInt64()
    {
        _state += 0x9E3779B97F4A7C15UL;
        var z = _state;
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
        return z ^ (z >> 31);
    }

    public double NextDouble() => (NextUInt64() >> 11) / (double)(1UL << 53);

    public double NextDouble(double min, double max) => min + (max - min) * NextDouble();

    public int NextInt(int minInclusive, int maxInclusive)
    {
        var span = (ulong)(maxInclusive - minInclusive + 1);
        return minInclusive + (int)(NextUInt64() % span);
    }
}

public sealed class CapsuleWormEngine
{
    private sealed class ChompState
    {
        public required string TargetId;
        public required WormRect HomeRect;
        public required double TargetS;
        public double Elapsed;
        public double Duration = 0.22;
    }

    private sealed class SwallowedApp
    {
        public required string Id;
        public required WormRect HomeRect;
        public required double OriginS;
        public double BellyProgress;
        public double Age;
    }

    private sealed class PoppingFlight
    {
        public required string Id;
        public required WormPoint StartPoint;
        public required WormPoint ControlPoint;
        public required WormPoint TargetPoint;
        public double Elapsed;
        public double Duration = 0.38;
    }

    private sealed class ParticleState
    {
        public required ulong Id;
        public required WormParticleKind Kind;
        public WormPoint Position;
        public WormVector Velocity;
        public double Size;
        public double Age;
        public double Lifetime;
        public double Rotation;
    }

    private sealed class FoodState
    {
        public required ulong Id;
        public required WormFoodKind Kind;
        public double TrackS;
        public double PulsePhase;
    }

    private SplitMix64Random _rng;
    private double _gaitPhase;
    private double _phaseElapsed;
    private double _phaseDuration;
    private double? _patrolTargetS;
    private int _patrolStopsRemaining;
    private string? _huntTargetId;
    private readonly Dictionary<string, double> _cooldowns = new(StringComparer.Ordinal);
    private ChompState? _chomp;
    private readonly List<SwallowedApp> _swallowed = new();
    private readonly List<PoppingFlight> _popping = new();
    private readonly List<ParticleState> _particles = new();
    private readonly List<FoodState> _foods = new();
    private ulong _nextParticleId = 1;
    private ulong _nextFoodId = 1;
    private int _gameGrowthCount;
    private string? _superFruitPinId;
    private double _superFruitRotateTimer;
    private double _manualReverseCooldown;
    private double? _alertDashTargetS;
    private double? _pendingPostEatGoalS;
    private bool _wantsHappyWiggleAfterRound;
    private WormPoint? _restAnchorPoint;
    private bool _needsSettledPublish;

    public CapsuleWormConfig Config { get; private set; }
    public WormPhase Phase { get; private set; } = WormPhase.Resting;
    public double HeadS { get; private set; }
    public double Direction { get; private set; } = 1;
    public int Score { get; private set; }
    public int Combo { get; private set; } = 1;
    public bool IsSnakeGameActive => Phase == WormPhase.SnakeGame || (Phase == WormPhase.Stunned && _foods.Count > 0);
    public int SwallowedAppCount => _swallowed.Count;
    public int ActivePoppingCount => _popping.Count;

    public CapsuleWormEngine(CapsuleWormConfig? config = null, ulong? seed = null)
    {
        Config = config ?? new CapsuleWormConfig();
        _rng = new SplitMix64Random(seed);
    }

    public void UpdateConfig(CapsuleWormConfig config)
    {
        var wasOff = Config.PatrolPace == CapsuleWormPatrolPace.Off;
        Config = config;
        if (config.PatrolPace == CapsuleWormPatrolPace.Off && !IsSnakeGameActive && Phase != WormPhase.AlertDash)
        {
            EjectAllSwallowedAppsImmediately();
            Phase = WormPhase.Resting;
            _phaseElapsed = 0;
        }
        else if (wasOff && config.PatrolPace == CapsuleWormPatrolPace.Continuous && Phase == WormPhase.Resting)
        {
            Phase = WormPhase.Peeking;
            _phaseElapsed = 0;
            _phaseDuration = 0.35;
        }
    }

    public void SyncRestAnchorPoint(WormPoint? anchorPoint, CapsulePerimeterTrack track)
    {
        _restAnchorPoint = anchorPoint;
        if (Phase == WormPhase.Resting)
        {
            HeadS = anchorPoint is { } pt
                ? track.Project(pt).Distance
                : track.TopCenterDistance();
        }
    }

    public double? NextRandomIdleWakeDelay() => Config.PatrolPace switch
    {
        CapsuleWormPatrolPace.Off => null,
        CapsuleWormPatrolPace.Calm => _rng.NextDouble(22.0, 44.0),
        CapsuleWormPatrolPace.Playful => _rng.NextDouble(8.0, 17.0),
        CapsuleWormPatrolPace.Continuous => _rng.NextDouble(1.8, 4.2),
        _ => null
    };

    public void TriggerPatrolOrEatRound(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets, bool preferEating)
    {
        if (IsSnakeGameActive) return;
        if (Phase == WormPhase.Resting)
        {
            HeadS = _restAnchorPoint is { } pt ? track.Project(pt).Distance : track.TopCenterDistance();
        }
        _needsSettledPublish = false;
        _alertDashTargetS = null;
        _pendingPostEatGoalS = null;
        _wantsHappyWiggleAfterRound = false;
        _phaseElapsed = 0;
        _phaseDuration = 0.42;
        Phase = WormPhase.Peeking;

        if (preferEating && Config.EatWatchedAppsEnabled && targets.Count > 0)
        {
            var pick = ChooseHuntTarget(track, targets);
            _huntTargetId = pick?.Id;
            _patrolTargetS = pick != null ? track.Project(new WormPoint(pick.ScreenRect.MidX, pick.ScreenRect.MidY)).Distance : null;
            _patrolStopsRemaining = 0;
        }
        else
        {
            ChooseNextPatrolLeg(track, targets);
        }
    }

    public void TriggerAlertDash(string? targetPinId, CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets)
    {
        EjectAllSwallowedAppsImmediately();
        _foods.Clear();
        _gameGrowthCount = 0;
        _superFruitPinId = null;

        if (!Config.AlertDashEnabled)
        {
            Phase = WormPhase.Resting;
            _phaseElapsed = 0;
            return;
        }

        if (Phase == WormPhase.Resting)
        {
            HeadS = _restAnchorPoint is { } pt ? track.Project(pt).Distance : track.TopCenterDistance();
        }

        double targetS;
        var matched = targetPinId != null ? targets.FirstOrDefault(t => t.Id == targetPinId) : null;
        if (matched != null)
        {
            var projected = track.Project(new WormPoint(matched.ScreenRect.MidX, matched.ScreenRect.MidY)).Distance;
            var offset = projected > 48 ? -34 : 34;
            targetS = track.NormalizeDistance(projected + offset);
        }
        else
        {
            targetS = _restAnchorPoint is { } pt ? track.Project(pt).Distance : track.TopCenterDistance();
        }

        var delta = track.ShortestSignedDelta(HeadS, targetS);
        Direction = delta >= 0 ? 1 : -1;
        _alertDashTargetS = targetS;
        _huntTargetId = null;
        _patrolTargetS = null;
        Phase = WormPhase.AlertDash;
        _phaseElapsed = 0;
        _phaseDuration = 2.0;
    }

    public void StartSnakeGame(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets)
    {
        EjectAllSwallowedAppsImmediately();
        _alertDashTargetS = null;
        _huntTargetId = null;
        _patrolTargetS = null;
        _pendingPostEatGoalS = null;
        if (Phase == WormPhase.Resting)
        {
            HeadS = _restAnchorPoint is { } pt ? track.Project(pt).Distance : track.TopCenterDistance();
        }
        Score = 0;
        Combo = 1;
        _gameGrowthCount = 1;
        _foods.Clear();
        _superFruitPinId = targets.Count > 0 ? targets[0].Id : null;
        _superFruitRotateTimer = 9.0;
        _manualReverseCooldown = 0;
        Phase = WormPhase.SnakeGame;
        _phaseElapsed = 0;
        _phaseDuration = 0;
        EnsureFoodCount(track, 2, false);
    }

    public void StopSnakeGame(CapsulePerimeterTrack track)
    {
        if (!IsSnakeGameActive) return;
        EjectAllSwallowedAppsImmediately();
        _foods.Clear();
        _gameGrowthCount = 0;
        _superFruitPinId = null;
        Combo = 1;
        Phase = WormPhase.Resting;
        _phaseElapsed = 0;
        _restAnchorPoint = track.Sample(HeadS).Point;
        _needsSettledPublish = true;
    }

    public void ReverseDirection()
    {
        Direction = -Direction;
        _manualReverseCooldown = 0.35;
    }

    public void EjectAllSwallowedAppsImmediately()
    {
        _chomp = null;
        _swallowed.Clear();
        _popping.Clear();
        _huntTargetId = null;
        if (Phase is WormPhase.Chomping or WormPhase.Digesting or WormPhase.Pooping or WormPhase.Stalking)
        {
            Phase = WormPhase.Resting;
            _phaseElapsed = 0;
        }
    }

    public CapsuleWormRenderFrame Step(
        double rawDt,
        CapsulePerimeterTrack track,
        IReadOnlyList<WormAppTarget> targets,
        WormStepInput input)
    {
        var dt = Math.Clamp(rawDt, 0, 0.05);

        foreach (var key in _cooldowns.Keys.ToList())
        {
            var next = _cooldowns[key] - dt;
            if (next <= 0) _cooldowns.Remove(key);
            else _cooldowns[key] = next;
        }
        if (_manualReverseCooldown > 0)
        {
            _manualReverseCooldown = Math.Max(0, _manualReverseCooldown - dt);
        }

        if (input.IsPointerHoveringRack && (_swallowed.Count > 0 || _chomp != null || _popping.Count > 0))
        {
            EjectAllSwallowedAppsImmediately();
        }

        StepPoppingFlights(dt);
        StepParticles(dt);

        if (Phase == WormPhase.Resting)
        {
            var settled = _needsSettledPublish ? _restAnchorPoint : null;
            _needsSettledPublish = false;
            return BuildRenderFrame(track, targets, input, settled);
        }

        _phaseElapsed += dt;

        if (input.IsPointerHoveringWorm && Phase != WormPhase.AlertDash)
        {
            StepSwallowedApps(dt * 0.45, 0);
            return BuildRenderFrame(track, targets, input, null);
        }

        switch (Phase)
        {
            case WormPhase.Peeking:
                _gaitPhase += dt * 4.5;
                if (_phaseElapsed >= _phaseDuration)
                {
                    Phase = _huntTargetId != null && Config.EatWatchedAppsEnabled && targets.Count > 0
                        ? WormPhase.Stalking
                        : WormPhase.Crawling;
                    _phaseElapsed = 0;
                    _phaseDuration = _rng.NextDouble(2.2, 5.0);
                }
                break;

            case WormPhase.Crawling:
            {
                const double speed = 78;
                var prevS = HeadS;
                AdvanceAlongTrack(speed * dt, track);
                var traveled = Math.Abs(track.ShortestSignedDelta(prevS, HeadS));
                _gaitPhase += dt * 7.2;
                StepSwallowedApps(dt, traveled);
                _ = SpawnReadyPopIfNeeded(track);

                if (Config.EatWatchedAppsEnabled && _swallowed.Count < 3 && !input.IsPointerHoveringRack)
                {
                    var candidate = NearbyUneatenTarget(track, targets, 86);
                    if (candidate != null)
                    {
                        _huntTargetId = candidate.Id;
                        Phase = WormPhase.Stalking;
                        _phaseElapsed = 0;
                    }
                }

                if (_patrolTargetS is { } goal)
                {
                    var rem = track.ShortestSignedDelta(HeadS, goal);
                    if (Math.Abs(rem) <= 14 || (!track.IsClosedLoop && (HeadS <= 1 || HeadS >= track.TotalLength - 1)))
                    {
                        if (_patrolStopsRemaining > 0)
                        {
                            _patrolStopsRemaining--;
                            ChooseNextPatrolLeg(track, targets);
                            Phase = WormPhase.Peeking;
                            _phaseElapsed = 0;
                            _phaseDuration = _rng.NextDouble(0.4, 0.9);
                        }
                        else if (_swallowed.Count == 0 && _popping.Count == 0)
                        {
                            FinishPatrolToRest(track);
                        }
                        else
                        {
                            _patrolTargetS = track.NormalizeDistance(HeadS + Direction * 64);
                        }
                    }
                    else
                    {
                        Direction = rem >= 0 ? 1 : -1;
                    }
                }
                else if (_phaseElapsed >= _phaseDuration && _swallowed.Count == 0 && _popping.Count == 0)
                {
                    FinishPatrolToRest(track);
                }
                break;
            }

            case WormPhase.Stalking:
            {
                var target = Config.EatWatchedAppsEnabled && !input.IsPointerHoveringRack && _huntTargetId != null
                    ? targets.FirstOrDefault(t => t.Id == _huntTargetId)
                    : null;
                if (target == null)
                {
                    _huntTargetId = null;
                    ChooseNextPatrolLeg(track, targets);
                    Phase = WormPhase.Crawling;
                    _phaseElapsed = 0;
                    break;
                }
                var targetS = track.Project(new WormPoint(target.ScreenRect.MidX, target.ScreenRect.MidY)).Distance;
                var delta = track.ShortestSignedDelta(HeadS, targetS);
                Direction = delta >= 0 ? 1 : -1;
                var speed = Math.Abs(delta) < 60 ? 96.0 : 86.0;
                var prevS = HeadS;
                AdvanceAlongTrack(speed * dt, track);
                var traveled = Math.Abs(track.ShortestSignedDelta(prevS, HeadS));
                _gaitPhase += dt * 8.6;
                StepSwallowedApps(dt, traveled);
                if (Math.Abs(delta) <= 18)
                {
                    BeginChomp(target, targetS, track);
                }
                break;
            }

            case WormPhase.Chomping:
                _gaitPhase += dt * 3.0;
                StepSwallowedApps(dt * 0.5, 0);
                if (_chomp != null)
                {
                    _chomp.Elapsed += dt;
                    if (_chomp.Elapsed >= _chomp.Duration)
                    {
                        CompleteChomp(_chomp, track);
                    }
                }
                else
                {
                    Phase = _swallowed.Count == 0 ? WormPhase.Crawling : WormPhase.Digesting;
                    _phaseElapsed = 0;
                }
                break;

            case WormPhase.Digesting:
            {
                const double speed = 86;
                var prevS = HeadS;
                AdvanceAlongTrack(speed * dt, track);
                var traveled = Math.Abs(track.ShortestSignedDelta(prevS, HeadS));
                _gaitPhase += dt * 7.8;
                StepSwallowedApps(dt, traveled);

                if (Config.EatWatchedAppsEnabled && _swallowed.Count < 3 && !input.IsPointerHoveringRack)
                {
                    var next = NearbyUneatenTarget(track, targets, 64);
                    if (next != null)
                    {
                        var nextS = track.Project(new WormPoint(next.ScreenRect.MidX, next.ScreenRect.MidY)).Distance;
                        var delta = track.ShortestSignedDelta(HeadS, nextS);
                        if (Math.Abs(delta) <= 18)
                        {
                            BeginChomp(next, nextS, track);
                            break;
                        }
                        _huntTargetId = next.Id;
                        Phase = WormPhase.Stalking;
                        _phaseElapsed = 0;
                        break;
                    }
                }

                if (SpawnReadyPopIfNeeded(track))
                {
                    Phase = WormPhase.Pooping;
                    _phaseElapsed = 0;
                    _phaseDuration = 0.24;
                }
                else if (_swallowed.Count == 0)
                {
                    if (_wantsHappyWiggleAfterRound)
                    {
                        _wantsHappyWiggleAfterRound = false;
                        Phase = WormPhase.HappyWiggle;
                        _phaseElapsed = 0;
                        _phaseDuration = 0.55;
                    }
                    else
                    {
                        Phase = WormPhase.Crawling;
                        _phaseElapsed = 0;
                    }
                }
                break;
            }

            case WormPhase.Pooping:
            {
                _gaitPhase += dt * 6.0;
                var prevS = HeadS;
                AdvanceAlongTrack(62 * dt, track);
                var traveled = Math.Abs(track.ShortestSignedDelta(prevS, HeadS));
                StepSwallowedApps(dt, traveled);
                if (_phaseElapsed >= _phaseDuration)
                {
                    if (_swallowed.Count > 0)
                    {
                        Phase = WormPhase.Digesting;
                        _phaseElapsed = 0;
                    }
                    else
                    {
                        Phase = WormPhase.HappyWiggle;
                        _phaseElapsed = 0;
                        _phaseDuration = 0.58;
                        var sample = track.Sample(HeadS);
                        SpawnCelebrationParticles(sample.Point, sample.InwardNormal);
                    }
                }
                break;
            }

            case WormPhase.HappyWiggle:
                _gaitPhase += dt * 11.5;
                if (_phaseElapsed >= _phaseDuration)
                {
                    if (Config.PatrolPace == CapsuleWormPatrolPace.Continuous)
                    {
                        ChooseNextPatrolLeg(track, targets);
                        Phase = WormPhase.Crawling;
                        _phaseElapsed = 0;
                    }
                    else if (_pendingPostEatGoalS != null || _rng.NextDouble() < 0.55)
                    {
                        var goal = _pendingPostEatGoalS ?? ClearRestTrackS(track, targets);
                        _pendingPostEatGoalS = null;
                        _patrolTargetS = goal;
                        _patrolStopsRemaining = 0;
                        Direction = track.ShortestSignedDelta(HeadS, goal) >= 0 ? 1 : -1;
                        Phase = WormPhase.Crawling;
                        _phaseElapsed = 0;
                    }
                    else
                    {
                        FinishPatrolToRest(track);
                    }
                }
                break;

            case WormPhase.AlertDash:
                if (_alertDashTargetS is not { } dashS)
                {
                    Phase = WormPhase.Resting;
                    _phaseElapsed = 0;
                    break;
                }
                var dashDelta = track.ShortestSignedDelta(HeadS, dashS);
                Direction = dashDelta >= 0 ? 1 : -1;
                AdvanceAlongTrack(Math.Min(Math.Abs(dashDelta), 260 * dt), track);
                _gaitPhase += dt * 15.0;
                if (Math.Abs(dashDelta) <= 8 || _phaseElapsed >= _phaseDuration)
                {
                    HeadS = dashS;
                    var sample = track.Sample(HeadS);
                    SpawnAlertParticles(sample.Point);
                    _alertDashTargetS = null;
                    Phase = WormPhase.Resting;
                    _phaseElapsed = 0;
                    _restAnchorPoint = sample.Point;
                    _needsSettledPublish = true;
                }
                break;

            case WormPhase.SnakeGame:
                StepSnakeGame(dt, track, targets, input);
                break;

            case WormPhase.Stunned:
                _gaitPhase += dt * 14.0;
                if (_phaseElapsed >= _phaseDuration)
                {
                    Phase = _foods.Count > 0 ? WormPhase.SnakeGame : WormPhase.Crawling;
                    _phaseElapsed = 0;
                }
                break;
        }

        WormPoint? settledOut = null;
        if (_needsSettledPublish)
        {
            _needsSettledPublish = false;
            settledOut = _restAnchorPoint;
        }
        return BuildRenderFrame(track, targets, input, settledOut);
    }

    private void StepSnakeGame(double dt, CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets, WormStepInput input)
    {
        if (_manualReverseCooldown <= 0 && input.PointerScreenPoint is { } pointer)
        {
            var proj = track.Project(pointer);
            if (proj.EdgeDistance <= 76)
            {
                var delta = track.ShortestSignedDelta(HeadS, proj.Distance);
                if (Math.Abs(delta) > 28)
                {
                    Direction = delta >= 0 ? 1 : -1;
                }
            }
        }

        var baseSpeed = 162.0 + Math.Min(75.0, Score * 0.25);
        var speed = input.IsTurboPressed ? baseSpeed * 1.72 : baseSpeed;
        var prevS = HeadS;
        AdvanceAlongTrack(speed * dt, track);
        var traveled = Math.Abs(track.ShortestSignedDelta(prevS, HeadS));
        _gaitPhase += dt * (input.IsTurboPressed ? 15.5 : 10.5);
        StepSwallowedApps(dt, traveled);
        _ = SpawnReadyPopIfNeeded(track);

        foreach (var food in _foods) food.PulsePhase += dt * 5.0;

        _superFruitRotateTimer -= dt;
        if (_superFruitRotateTimer <= 0 && targets.Count > 0)
        {
            _superFruitRotateTimer = 10.0;
            var candidates = targets.Where(t =>
                _swallowed.All(s => s.Id != t.Id) && _popping.All(p => p.Id != t.Id)).ToList();
            if (candidates.Count > 0)
            {
                _superFruitPinId = candidates[_rng.NextInt(0, candidates.Count - 1)].Id;
            }
        }

        for (var i = _foods.Count - 1; i >= 0; i--)
        {
            var food = _foods[i];
            if (Math.Abs(track.ShortestSignedDelta(HeadS, food.TrackS)) > 20) continue;
            _foods.RemoveAt(i);
            var sample = track.Sample(food.TrackS);
            switch (food.Kind)
            {
                case WormFoodKind.Star:
                    Score += 10 * Combo;
                    Combo = Math.Min(5, Combo + 1);
                    _gameGrowthCount = Math.Min(8, _gameGrowthCount + 1);
                    Config.MiniGameHighScore = Math.Max(Config.MiniGameHighScore, Score);
                    SpawnFoodBurstParticles(sample.Point, WormParticleKind.Sparkle, 6);
                    break;
                case WormFoodKind.Treat:
                    Score += 20 * Combo;
                    Combo = Math.Min(5, Combo + 1);
                    _gameGrowthCount = Math.Min(8, _gameGrowthCount + 1);
                    Config.MiniGameHighScore = Math.Max(Config.MiniGameHighScore, Score);
                    SpawnFoodBurstParticles(sample.Point, WormParticleKind.Heart, 5);
                    break;
                case WormFoodKind.Hazard:
                    Combo = 1;
                    _gameGrowthCount = Math.Max(0, _gameGrowthCount - 1);
                    SpawnFoodBurstParticles(sample.Point, WormParticleKind.Puff, 6);
                    Phase = WormPhase.Stunned;
                    _phaseElapsed = 0;
                    _phaseDuration = 0.6;
                    break;
            }
        }

        if (!input.IsPointerHoveringRack && _superFruitPinId != null)
        {
            var target = targets.FirstOrDefault(t => t.Id == _superFruitPinId);
            if (target != null && _swallowed.All(s => s.Id != target.Id) && _popping.All(p => p.Id != target.Id))
            {
                var targetS = track.Project(new WormPoint(target.ScreenRect.MidX, target.ScreenRect.MidY)).Distance;
                if (Math.Abs(track.ShortestSignedDelta(HeadS, targetS)) <= 20)
                {
                    Score += 30 * Combo;
                    Combo = Math.Min(5, Combo + 1);
                    Config.MiniGameHighScore = Math.Max(Config.MiniGameHighScore, Score);
                    Config.LifetimeEatenCount++;
                    _swallowed.Add(new SwallowedApp
                    {
                        Id = target.Id,
                        HomeRect = target.ScreenRect,
                        OriginS = targetS,
                        BellyProgress = 0.05
                    });
                    _superFruitPinId = null;
                    _superFruitRotateTimer = 6.0;
                    SpawnFoodBurstParticles(track.Sample(targetS).Point, WormParticleKind.Sparkle, 7);
                }
            }
        }

        EnsureFoodCount(track, 2, Score >= 40);
    }

    private void EnsureFoodCount(CapsulePerimeterTrack track, int desiredFoods, bool allowHazards)
    {
        var regularCount = _foods.Count(f => f.Kind != WormFoodKind.Hazard);
        for (var i = regularCount; i < desiredFoods; i++)
        {
            var s = RandomClearTrackS(track, 90);
            var kind = _rng.NextDouble() < 0.25 ? WormFoodKind.Treat : WormFoodKind.Star;
            _foods.Add(new FoodState { Id = _nextFoodId++, Kind = kind, TrackS = s, PulsePhase = _rng.NextDouble(0, 6.28) });
        }
        if (allowHazards && _foods.All(f => f.Kind != WormFoodKind.Hazard) && _rng.NextDouble() < 0.35)
        {
            _foods.Add(new FoodState { Id = _nextFoodId++, Kind = WormFoodKind.Hazard, TrackS = RandomClearTrackS(track, 120) });
        }
    }

    private double RandomClearTrackS(CapsulePerimeterTrack track, double minDist)
    {
        for (var i = 0; i < 8; i++)
        {
            var candidate = _rng.NextDouble(0.05, 0.95) * track.TotalLength;
            if (Math.Abs(track.ShortestSignedDelta(HeadS, candidate)) >= minDist) return candidate;
        }
        return track.NormalizeDistance(HeadS + track.TotalLength * 0.4);
    }

    private void AdvanceAlongTrack(double step, CapsulePerimeterTrack track)
    {
        var raw = HeadS + Direction * step;
        if (track.IsClosedLoop)
        {
            HeadS = track.NormalizeDistance(raw);
            return;
        }
        if (raw <= 0)
        {
            HeadS = 0;
            Direction = 1;
        }
        else if (raw >= track.TotalLength)
        {
            HeadS = track.TotalLength;
            Direction = -1;
        }
        else
        {
            HeadS = raw;
        }
    }

    private void BeginChomp(WormAppTarget target, double targetS, CapsulePerimeterTrack track)
    {
        _huntTargetId = null;
        _chomp = new ChompState
        {
            TargetId = target.Id,
            HomeRect = target.ScreenRect,
            TargetS = targetS
        };
        Phase = WormPhase.Chomping;
        _phaseElapsed = 0;
        SpawnFoodBurstParticles(track.Sample(HeadS).Point, WormParticleKind.Crumb, 4);
    }

    private void CompleteChomp(ChompState chomp, CapsulePerimeterTrack track)
    {
        _chomp = null;
        Config.LifetimeEatenCount++;
        _cooldowns[chomp.TargetId] = 14.0;
        _swallowed.Add(new SwallowedApp
        {
            Id = chomp.TargetId,
            HomeRect = chomp.HomeRect,
            OriginS = chomp.TargetS,
            BellyProgress = 0.04
        });
        _wantsHappyWiggleAfterRound = true;
        Phase = WormPhase.Digesting;
        _phaseElapsed = 0;
        SpawnFoodBurstParticles(track.Sample(HeadS).Point, WormParticleKind.Sparkle, 4);
    }

    private void StepSwallowedApps(double dt, double traveledDistance)
    {
        if (_swallowed.Count == 0) return;
        var bodySpan = Math.Max(72.0, CurrentSegmentCount() * 14.0);
        foreach (var item in _swallowed)
        {
            item.Age += dt;
            var gain = dt * 0.65 + (traveledDistance / bodySpan) * 0.7;
            item.BellyProgress = Math.Min(1.0, item.BellyProgress + gain);
        }
    }

    private bool SpawnReadyPopIfNeeded(CapsulePerimeterTrack track)
    {
        var idx = _swallowed.FindIndex(item =>
            item.BellyProgress >= 1.0 &&
            (Math.Abs(track.ShortestSignedDelta(item.OriginS, HeadS)) >= 34 || item.Age >= 1.8));
        if (idx < 0) return false;

        var item = _swallowed[idx];
        _swallowed.RemoveAt(idx);
        var poses = ComputeSegmentPoses(track, 11.5);
        var tailPose = poses[^1];
        var tailPt = tailPose.Center;
        var inward = tailPose.InwardNormal;
        var targetPt = new WormPoint(item.HomeRect.MidX, item.HomeRect.MidY);
        var controlPt = new WormPoint(
            (tailPt.X + targetPt.X) * 0.5 + inward.Dx * 22,
            (tailPt.Y + targetPt.Y) * 0.5 + inward.Dy * 22);
        _popping.Add(new PoppingFlight
        {
            Id = item.Id,
            StartPoint = tailPt,
            ControlPoint = controlPt,
            TargetPoint = targetPt
        });
        SpawnPopParticles(tailPt, inward);
        return true;
    }

    private void StepPoppingFlights(double dt)
    {
        for (var i = _popping.Count - 1; i >= 0; i--)
        {
            _popping[i].Elapsed += dt;
            if (_popping[i].Elapsed >= _popping[i].Duration)
            {
                var landed = _popping[i];
                _popping.RemoveAt(i);
                SpawnFoodBurstParticles(landed.TargetPoint, WormParticleKind.Sparkle, 4);
            }
        }
    }

    private void StepParticles(double dt)
    {
        for (var i = _particles.Count - 1; i >= 0; i--)
        {
            var p = _particles[i];
            p.Age += dt;
            if (p.Age >= p.Lifetime)
            {
                _particles.RemoveAt(i);
            }
            else
            {
                p.Position = new WormPoint(p.Position.X + p.Velocity.Dx * dt, p.Position.Y + p.Velocity.Dy * dt);
                p.Velocity = new WormVector(p.Velocity.Dx * 0.94, p.Velocity.Dy * 0.94);
                p.Rotation += dt * 3.4;
            }
        }
    }

    private void FinishPatrolToRest(CapsulePerimeterTrack track)
    {
        Phase = WormPhase.Resting;
        _phaseElapsed = 0;
        _huntTargetId = null;
        _patrolTargetS = null;
        _restAnchorPoint = track.Sample(HeadS).Point;
        _needsSettledPublish = true;
    }

    private void ChooseNextPatrolLeg(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets)
    {
        if (Config.EatWatchedAppsEnabled && targets.Count > 0 && _rng.NextDouble() < 0.62)
        {
            var hunt = ChooseHuntTarget(track, targets);
            if (hunt != null)
            {
                _huntTargetId = hunt.Id;
                _patrolTargetS = track.Project(new WormPoint(hunt.ScreenRect.MidX, hunt.ScreenRect.MidY)).Distance;
                Direction = track.ShortestSignedDelta(HeadS, _patrolTargetS.Value) >= 0 ? 1 : -1;
                _patrolStopsRemaining = 0;
                return;
            }
        }

        _huntTargetId = null;
        var goal = ClearRestTrackS(track, targets);
        _patrolTargetS = goal;
        Direction = track.ShortestSignedDelta(HeadS, goal) >= 0 ? 1 : -1;
        _patrolStopsRemaining = _rng.NextInt(0, 1);
    }

    private double ClearRestTrackS(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets)
    {
        for (var i = 0; i < 10; i++)
        {
            var candidate = _rng.NextDouble(0.08, 0.92) * track.TotalLength;
            var pt = track.Sample(candidate).Point;
            var overlaps = targets.Any(t => t.ScreenRect.Inflate(24, 24).Contains(pt));
            if (!overlaps && Math.Abs(track.ShortestSignedDelta(HeadS, candidate)) >= 90) return candidate;
        }
        return track.TopCenterDistance();
    }

    private WormAppTarget? ChooseHuntTarget(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets)
    {
        var eligible = targets.Where(t =>
            !_cooldowns.ContainsKey(t.Id) &&
            _swallowed.All(s => s.Id != t.Id) &&
            _popping.All(p => p.Id != t.Id)).ToList();
        var pool = eligible.Count > 0 ? eligible : targets;
        return pool.OrderBy(t =>
        {
            var s = track.Project(new WormPoint(t.ScreenRect.MidX, t.ScreenRect.MidY)).Distance;
            return Math.Abs(track.ShortestSignedDelta(HeadS, s));
        }).FirstOrDefault();
    }

    private WormAppTarget? NearbyUneatenTarget(CapsulePerimeterTrack track, IReadOnlyList<WormAppTarget> targets, double maxDist) =>
        targets.FirstOrDefault(t =>
        {
            if (_cooldowns.ContainsKey(t.Id) || _swallowed.Any(s => s.Id == t.Id) || _popping.Any(p => p.Id == t.Id))
                return false;
            var s = track.Project(new WormPoint(t.ScreenRect.MidX, t.ScreenRect.MidY)).Distance;
            return Math.Abs(track.ShortestSignedDelta(HeadS, s)) <= maxDist;
        });

    private void SpawnPopParticles(WormPoint pt, WormVector inward)
    {
        for (var i = 0; i < 6; i++)
        {
            var angle = i * (Math.PI / 3.0) + _rng.NextDouble(-0.35, 0.35);
            var speed = _rng.NextDouble(24, 54);
            _particles.Add(new ParticleState
            {
                Id = _nextParticleId++,
                Kind = i % 2 == 0 ? WormParticleKind.Sparkle : WormParticleKind.Puff,
                Position = pt,
                Velocity = new WormVector(Math.Cos(angle) * speed + inward.Dx * 22, Math.Sin(angle) * speed + inward.Dy * 22),
                Size = _rng.NextDouble(4.5, 8.0),
                Lifetime = _rng.NextDouble(0.36, 0.56),
                Rotation = _rng.NextDouble(0, 3.14)
            });
        }
    }

    private void SpawnCelebrationParticles(WormPoint pt, WormVector inward)
    {
        for (var i = 0; i < 4; i++)
        {
            var spread = (i - 1) * 14.0;
            _particles.Add(new ParticleState
            {
                Id = _nextParticleId++,
                Kind = i == 0 ? WormParticleKind.Heart : WormParticleKind.Sparkle,
                Position = new WormPoint(pt.X + inward.Dx * 10, pt.Y + inward.Dy * 10),
                Velocity = new WormVector(inward.Dx * 32 + spread * 0.4, inward.Dy * 32 - 18),
                Size = i == 0 ? 9 : 6,
                Lifetime = 0.62
            });
        }
    }

    private void SpawnAlertParticles(WormPoint pt)
    {
        for (var i = 0; i < 4; i++)
        {
            var angle = i * (Math.PI * 0.5);
            _particles.Add(new ParticleState
            {
                Id = _nextParticleId++,
                Kind = i == 0 ? WormParticleKind.AlertRing : WormParticleKind.Sparkle,
                Position = pt,
                Velocity = new WormVector(Math.Cos(angle) * 20, Math.Sin(angle) * 20),
                Size = i == 0 ? 18 : 5,
                Lifetime = 0.45
            });
        }
    }

    private void SpawnFoodBurstParticles(WormPoint pt, WormParticleKind kind, int count)
    {
        for (var i = 0; i < count; i++)
        {
            var angle = (i / (double)Math.Max(1, count)) * (Math.PI * 2.0) + _rng.NextDouble(-0.2, 0.2);
            var speed = _rng.NextDouble(22, 52);
            _particles.Add(new ParticleState
            {
                Id = _nextParticleId++,
                Kind = kind,
                Position = pt,
                Velocity = new WormVector(Math.Cos(angle) * speed, Math.Sin(angle) * speed),
                Size = _rng.NextDouble(4.5, 7.5),
                Lifetime = _rng.NextDouble(0.34, 0.52),
                Rotation = angle
            });
        }
    }

    private int CurrentSegmentCount() => Math.Clamp(4 + _swallowed.Count + _gameGrowthCount, 4, 12);

    private List<WormSegmentPose> ComputeSegmentPoses(CapsulePerimeterTrack track, double baseRadius)
    {
        var count = CurrentSegmentCount();
        var baseGap = baseRadius * 1.18;
        var distances = new double[count];
        distances[0] = HeadS;

        for (var i = 1; i < count; i++)
        {
            var wave = Math.Sin(_gaitPhase - i * 0.85);
            var gap = baseGap * (1.0 - 0.28 * wave);
            distances[i] = track.NormalizeDistance(distances[i - 1] - Direction * gap);
        }

        var bellyAssignments = new Dictionary<int, (SwallowedApp App, double Bulge)>();
        if (count > 1)
        {
            foreach (var swallowed in _swallowed)
            {
                var floatSeg = 1.0 + swallowed.BellyProgress * Math.Max(1, count - 2);
                var segIdx = Math.Clamp((int)Math.Round(floatSeg), 1, count - 1);
                var bulge = Math.Max(0.35, 1.0 - Math.Abs(floatSeg - segIdx) * 0.6);
                if (!bellyAssignments.ContainsKey(segIdx))
                {
                    bellyAssignments[segIdx] = (swallowed, bulge);
                }
            }
        }

        var poses = new List<WormSegmentPose>(count);
        for (var i = 0; i < count; i++)
        {
            var sample = track.Sample(distances[i]);
            var archWave = Math.Max(0, Math.Sin(_gaitPhase - i * 0.85));
            var archFactor = (i == 0 || i == count - 1) ? 0.15 : 1.0;
            var archLift = archWave * 5.2 * archFactor;
            var taper = i == 0 ? 1.10 : (i == count - 1 ? 0.80 : 0.96);

            var hasBelly = bellyAssignments.TryGetValue(i, out var belly);
            var bulge = hasBelly ? belly.Bulge : 0;
            var radius = baseRadius * taper * (1.0 + bulge * 0.42);
            var center = new WormPoint(
                sample.Point.X + sample.InwardNormal.Dx * (archLift + bulge * 2.0),
                sample.Point.Y + sample.InwardNormal.Dy * (archLift + bulge * 2.0));

            poses.Add(new WormSegmentPose(
                i,
                center,
                radius,
                new WormVector(sample.Tangent.Dx * Direction, sample.Tangent.Dy * Direction),
                sample.InwardNormal,
                sample.Edge,
                Math.Sin(_gaitPhase - i * 1.15),
                hasBelly ? belly.App.Id : null,
                bulge));
        }
        return poses;
    }

    private CapsuleWormRenderFrame BuildRenderFrame(
        CapsulePerimeterTrack track,
        IReadOnlyList<WormAppTarget> targets,
        WormStepInput input,
        WormPoint? settledPoint)
    {
        var isActive = Phase != WormPhase.Resting || _popping.Count > 0 || _particles.Count > 0;
        var poses = ComputeSegmentPoses(track, input.BaseBodyRadius);
        var headSample = track.Sample(HeadS);
        var headPoint = poses.Count > 0 ? poses[0].Center : headSample.Point;

        var mouthOpen = _chomp != null
            ? Math.Sin(Math.Clamp(_chomp.Elapsed / Math.Max(0.01, _chomp.Duration), 0, 1) * Math.PI)
            : 0;

        WormVector gazeVector;
        if (_chomp != null)
        {
            var dx = _chomp.HomeRect.MidX - headPoint.X;
            var dy = _chomp.HomeRect.MidY - headPoint.Y;
            var d = Math.Max(1, Hypot(dx, dy));
            gazeVector = new WormVector(dx / d, dy / d);
        }
        else if (_huntTargetId != null && targets.FirstOrDefault(t => t.Id == _huntTargetId) is { } hunt)
        {
            var dx = hunt.ScreenRect.MidX - headPoint.X;
            var dy = hunt.ScreenRect.MidY - headPoint.Y;
            var d = Math.Max(1, Hypot(dx, dy));
            gazeVector = new WormVector(dx / d, dy / d);
        }
        else if (input.PointerScreenPoint is { } ptr && Hypot(ptr.X - headPoint.X, ptr.Y - headPoint.Y) <= 180)
        {
            var dx = ptr.X - headPoint.X;
            var dy = ptr.Y - headPoint.Y;
            var d = Math.Max(1, Hypot(dx, dy));
            gazeVector = new WormVector(dx / d, dy / d);
        }
        else
        {
            gazeVector = new WormVector(headSample.Tangent.Dx * Direction * 0.75, headSample.Tangent.Dy * Direction * 0.75);
        }

        var reactions = new Dictionary<string, WormAppReaction>(StringComparer.Ordinal);
        foreach (var s in _swallowed) reactions[s.Id] = WormAppReaction.InsideBelly;
        if (_chomp != null)
        {
            reactions[_chomp.TargetId] = WormAppReaction.BeingEaten(
                Math.Clamp(_chomp.Elapsed / Math.Max(0.01, _chomp.Duration), 0, 1),
                headPoint);
        }

        var poppingIcons = new List<WormPoppingIcon>(_popping.Count);
        foreach (var f in _popping)
        {
            var t = Math.Clamp(f.Elapsed / Math.Max(0.01, f.Duration), 0, 1);
            var omt = 1.0 - t;
            var pt = new WormPoint(
                omt * omt * f.StartPoint.X + 2 * omt * t * f.ControlPoint.X + t * t * f.TargetPoint.X,
                omt * omt * f.StartPoint.Y + 2 * omt * t * f.ControlPoint.Y + t * t * f.TargetPoint.Y);
            var scale = t < 0.72
                ? 0.55 + (t / 0.72) * 0.60
                : 1.15 - 0.15 * Math.Sin(((t - 0.72) / 0.28) * Math.PI * 0.5);
            poppingIcons.Add(new WormPoppingIcon(f.Id, pt, t, scale, (1.0 - t) * 18.0 * Direction));
            reactions[f.Id] = WormAppReaction.PoppingOut(t, f.StartPoint, f.TargetPoint);
        }

        if (!input.IsPointerHoveringRack &&
            Phase is WormPhase.Stalking or WormPhase.Crawling or WormPhase.Digesting &&
            Config.EatWatchedAppsEnabled)
        {
            foreach (var target in targets)
            {
                if (reactions.ContainsKey(target.Id)) continue;
                var dist = Hypot(target.ScreenRect.MidX - headPoint.X, target.ScreenRect.MidY - headPoint.Y);
                if (dist < 64)
                {
                    reactions[target.Id] = WormAppReaction.Approaching(Math.Clamp((64 - dist) / 64, 0, 1));
                }
            }
        }

        var renderedParticles = _particles.Select(p =>
        {
            var progress = Math.Clamp(p.Age / Math.Max(0.01, p.Lifetime), 0, 1);
            return new WormParticle(p.Id, p.Kind, p.Position, p.Size * (1.0 - progress * 0.35), Math.Max(0, 1.0 - progress), p.Rotation);
        }).ToList();

        var hitRect = new WormRect(0, 0, 0, 0);
        foreach (var pose in poses)
        {
            var r = pose.Radius + 6;
            hitRect = hitRect.Union(new WormRect(pose.Center.X - r, pose.Center.Y - r, r * 2, r * 2));
        }
        if (hitRect.IsEmpty)
        {
            hitRect = new WormRect(headPoint.X - 16, headPoint.Y - 16, 32, 32);
        }

        var panelRect = hitRect.Inflate(24, 24);
        foreach (var icon in poppingIcons)
        {
            panelRect = panelRect.Union(new WormRect(icon.CurrentPoint.X - 20, icon.CurrentPoint.Y - 20, 40, 40));
        }
        foreach (var pt in renderedParticles)
        {
            panelRect = panelRect.Union(new WormRect(pt.Position.X - 14, pt.Position.Y - 14, 28, 28));
        }

        WormMiniGameSnapshot? miniGame = null;
        if (IsSnakeGameActive)
        {
            var foodItems = _foods.Select(f =>
            {
                var sample = track.Sample(f.TrackS);
                return new WormFoodItem(f.Id, f.Kind, f.TrackS, sample.Point, sample.InwardNormal, f.PulsePhase);
            }).ToList();

            const double hudW = 96;
            const double hudH = 26;
            var hudCenter = new WormPoint(
                headPoint.X + headSample.InwardNormal.Dx * 34,
                headPoint.Y + headSample.InwardNormal.Dy * 26);
            var hudRect = new WormRect(
                Math.Clamp(hudCenter.X - hudW * 0.5, track.WorkArea.Left + 6, track.WorkArea.Right - hudW - 6),
                Math.Clamp(hudCenter.Y - hudH * 0.5, track.WorkArea.Top + 6, track.WorkArea.Bottom - hudH - 6),
                hudW,
                hudH);
            panelRect = panelRect.Union(hudRect.Inflate(6, 6));
            miniGame = new WormMiniGameSnapshot(Score, Config.MiniGameHighScore, Combo, _gameGrowthCount, foodItems, _superFruitPinId, hudRect);
        }

        var clamped = panelRect.Intersect(track.WorkArea);
        var safePanel = clamped.IsEmpty ? hitRect : clamped;

        var mood = (input.IsPointerHoveringWorm && Phase != WormPhase.AlertDash)
            ? WormMood.PausedHover
            : Phase switch
            {
                WormPhase.Resting => WormMood.Idle,
                WormPhase.Peeking => WormMood.Peeking,
                WormPhase.Crawling => WormMood.Crawling,
                WormPhase.Stalking => WormMood.Stalking,
                WormPhase.Chomping => WormMood.Chomping,
                WormPhase.Digesting => WormMood.Digesting,
                WormPhase.Pooping or WormPhase.HappyWiggle => WormMood.Happy,
                WormPhase.AlertDash => WormMood.AlertDash,
                WormPhase.SnakeGame => WormMood.Crawling,
                WormPhase.Stunned => WormMood.Stunned,
                _ => WormMood.Idle
            };

        var highFps = _chomp != null || _popping.Count > 0 || _particles.Count > 0
            || Phase is WormPhase.AlertDash or WormPhase.Pooping or WormPhase.HappyWiggle || IsSnakeGameActive;

        return new CapsuleWormRenderFrame(
            Phase,
            mood,
            isActive,
            IsSnakeGameActive,
            HeadS,
            Direction,
            headSample.Edge,
            headPoint,
            gazeVector,
            mouthOpen,
            poses,
            poppingIcons,
            renderedParticles,
            reactions,
            miniGame,
            hitRect,
            safePanel,
            highFps,
            settledPoint);
    }

    private static double Hypot(double dx, double dy) => Math.Sqrt(dx * dx + dy * dy);
}
