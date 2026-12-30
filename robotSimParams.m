% Workspace parameters for IntelligentBinPickingCosmos: run IBP init, then apply cam2 overrides.

if ~exist('TargetEnvs', 'class')
    error('IBP dependencies not on path. Run projectStartup first (see README).');
end

% initSim3DRobotModelParam must be called explicitly — initRobotModelParam
% skips it when targetEnv already exists in the workspace.
initSim3DRobotModelParam;

% Standard IBP init — loads all buses, robot model, bin params, enums
targetEnv = TargetEnvs.Sim3d;
initRobotModelParam;

% cam2 overrides (camera repositioned higher for better bin + workspace visibility)
camera_loc     = [0.50, 0, 1.50];   % cam1 default: [0.48, 0, 1.15]
maxBinDistance = 0.95;              % cam1 default: 0.60 m

% Alias for the Cosmos task planner (matches initPlannerCosmos expectation)
MaxDetections = maxObjectDetection;  % = 8, set by initRobotModelParam

% Define cosmosTaskPlannerBus (and the block I/O buses) in base workspace
initPlannerCosmos();

% Widen grasp region: IBP default ([0.014 0.014 0.023) for world-frame positions.
graspRegionTranslation = [0.028 0.028 0.035];

% Part layout seed read by initSim3DRobotModelParam above ([] = shipped layout).
% Kept if already set so a model reload does not reset a layout picked by the
% Reshuffle Layout button.
if ~exist('actorSeed', 'var')
    actorSeed = [];
end

% Verifier -> planner retry loop (Task Scheduler): plan + verify at most
% maxAttempts times; the robot settles at home for homeSettleTime (s) before
% every plan and verify.
maxAttempts    = 2;
homeSettleTime = 0.2;
% Hold (s) between the final verdict and the stop, so the camera still logs
% frames after the verification.
stopDelay      = 1;
