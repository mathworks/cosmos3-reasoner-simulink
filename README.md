# Intelligent Bin Picking in Simulink Using NVIDIA Cosmos 3

[![View on File Exchange](https://www.mathworks.com/matlabcentral/images/matlab-file-exchange.svg)](https://www.mathworks.com/matlabcentral/fileexchange/185673-intelligent-bin-picking-in-simulink-using-nvidia-cosmos-3)
[![Open in MATLAB Online](https://www.mathworks.com/images/responsive/global/open-in-matlab-online.svg)](https://matlab.mathworks.com/open/fileexchange/v1?id=185673)

This project shows how to integrate the NVIDIA&reg; Cosmos&trade; 3 Reasoner, a vision-language reasoning model for Physical AI, into Simulink&reg; for intelligent robot bin picking, turning a natural-language task and an overhead camera image into a verified pick-and-place plan.

<img src="images/VLM-and-Robotics-Tools.svg" alt="VLM Task Planning" width="800">

- [Overview](#overview)
- [Requirements](#requirements)
- [Setup](#setup)
- [Getting Started](#getting-started)
- [Calling Cosmos 3 from Simulink](#calling-cosmos-3-from-simulink)
- [Limitations](#limitations)
- [Safety](#safety)
- [Conclusions](#conclusions)
- [References](#references)
- [Community Support](#community-support)
- [License](#license)

## Overview

[NVIDIA Cosmos 3](https://github.com/nvidia/cosmos) is a family of AI foundation models for Physical AI. The Cosmos 3 reasoner is a vision-language model that understands a camera image in physical, spatial terms and turns a natural-language instruction into robot-actionable outputs such as object locations, pick sequences, and placement targets. Cosmos 3 is self-hosted: it runs on your own GPU server and is served through an OpenAI&reg;-compatible API.

This project adapts the [Intelligent Bin Picking System in Simulink](https://www.mathworks.com/help/robotics/ug/intelligent-bin-picking-system-in-simulink.html) example, in which a robot arm picks parts from a bin using an overhead camera. The original example uses a Mask R-CNN object detector and fixed pick rules; this project replaces both with Cosmos 3, so you define a new task by writing a natural-language instruction instead of training a detector or hand-coding which parts to pick, in what order, and where to place them. The model is organized into three regions, shown in the figure below: the **Cosmos 3 reasoner blocks**, **Trajectory Generation**, and **Simulation/Deployment**.

<img src="images/IntelligentBinPickingCosmos.svg" alt="IntelligentBinPickingCosmos model" width=1200>

**Cosmos 3 reasoner blocks.** Two blocks call Cosmos 3. The **Task Planner** takes the camera image and your instruction (for example, *"Place all elbow fittings on the right table"*) and returns which objects to pick, where to place each one, and in what order. After the robot finishes, the **Task Verifier** compares the before and after images and reports whether the task succeeded, with a short explanation (for example, *"Task successful. All objects placed correctly."*). If it failed, the robot tries again.

**Trajectory Generation.** Cosmos 3 decides *what* to move and *where*, but not *how* the robot moves. The **Trajectory Generator** converts the planned pick and drop points from image pixels to 3D positions using the depth image, then plans a collision-free path for the arm with the CHOMP (Covariant Hamiltonian Optimization for Motion Planning) motion planner from the original example. Because motion planning stays classical, the motion planner, not the model, computes the arm's path.

**Simulation/Deployment.** The **Simulation** block renders the robot, bins, and parts in a 3D scene and provides the camera images that Cosmos 3 sees. Because the Cosmos 3 blocks only take images in and send plans out, you can replace this block with a real camera and robot without changing them.

## Requirements

### MathWorks Products

Requires MATLAB&reg; R2026a or newer.
- [Robotics System Toolbox&trade;](https://www.mathworks.com/products/robotics.html)
- [Simulink&reg;](https://www.mathworks.com/products/simulink.html)
- [Stateflow&reg;](https://www.mathworks.com/products/stateflow.html)
- [Simulink 3D Animation&trade;](https://www.mathworks.com/products/3d-animation.html)
- [Computer Vision Toolbox&trade;](https://www.mathworks.com/products/computer-vision.html)
- [Optimization Toolbox&trade;](https://www.mathworks.com/products/optimization.html)

MATLAB needs a [supported C/C++ compiler](https://www.mathworks.com/support/requirements/supported-compilers.html);
check with `mex -setup C++`. On Windows&reg;, you can install
[MATLAB Support for MinGW&reg;-w64 C/C++/Fortran&reg; Compiler](https://www.mathworks.com/matlabcentral/fileexchange/52848-matlab-support-for-mingw-w64-c-c-fortran-compiler).

### 3rd Party Products

- [Python&reg;](https://www.python.org/) 3.13: MATLAB and Python cosimulation for Cosmos calls
- [openai](https://pypi.org/project/openai/): client for the OpenAI-compatible endpoint
- [Pillow](https://pypi.org/project/Pillow/): image encoding
- [numpy](https://numpy.org/): array interchange between MATLAB and Python
- [huggingface_hub](https://github.com/huggingface/huggingface_hub): downloads Cosmos 3 models
- [vllm/vllm-openai:cosmos3](https://hub.docker.com/r/vllm/vllm-openai): serves Cosmos 3 over an OpenAI-compatible API.
- [Docker&reg;](https://docs.docker.com/desktop/setup/install/linux/): runs the server container.

See the [Setup](#setup) section for how to install these.

## Setup

### Install the Python Environment

Run once after cloning the project. In MATLAB, from the repo root, download the Python 3.13
environment and client packages, then verify the install:

```matlab
installPythonEnvironment
runtests("test/testPythonEnvironment.m")
```

`testPythonEnvironment` confirms the bundled interpreter reports Python 3.13 and that the
client packages (`openai`, `Pillow`, `numpy`) import.

### Install the Intelligent Bin Picking System in Simulink Example

Fetch the
[Intelligent Bin Picking System in Simulink](https://www.mathworks.com/help/robotics/ug/intelligent-bin-picking-system-in-simulink.html)
example, then verify the install:

```matlab
installBinPickingExample
runtests("test/testBinPickingExample.m")
```

`testBinPickingExample` confirms the required MathWorks products are installed, the example
files were fetched, and the models simulate without error.

### Set Up the Cosmos 3 vLLM Server

Cosmos 3 runs on a separate OpenAI-compatible server on a Linux&reg; GPU host, not inside
MATLAB. To set it up with vLLM in Docker, follow
[Set Up the Cosmos 3 vLLM Server](docs/CosmosServerSetup.md).
This project was tested with Cosmos3-Nano on an NVIDIA RTX&trade; PRO 6000 workstation.

### Set Up the Cosmos 3 Client

The client is the MATLAB side of this project, which sends images and tasks to the Cosmos 3
server. The two talk only over the OpenAI-compatible HTTP API, so they can share one machine or
run on two. The client runs on any OS (Windows, macOS&reg;, or
Linux); you can also run it on the server itself if that machine has MATLAB installed.

Once the `cosmos3-reasoner-vllm` container is running, set two environment variables in your
MATLAB session: `REASONER_BASE_URL` tells the project where to reach the server, and
`REASONER_API_KEY` is the key you created when you started it. These values last only for the
current MATLAB session, so set them again each time you start MATLAB:

```matlab
HOST = "localhost";   % or the server's hostname/IP if it runs on another machine
PORT = 8000;          % vLLM default
setenv("REASONER_BASE_URL", "http://" + HOST + ":" + PORT + "/v1")
setenv("REASONER_API_KEY", "<your API key>")
```

Run the test to check that the server is reachable and confirm which model is served:

```matlab
runtests("test/tCosmosClient.m")
```

The tests pass and print the served model, for example:

> Served model: Cosmos3-Nano

## Getting Started

At the start of each MATLAB session, set the environment variables from [Set Up the Cosmos 3 Client](#set-up-the-cosmos-3-client), then run `projectstartup` to configure paths, the Python environment, and the workspace parameters:

```matlab
projectstartup
```

### Scene Reference

This project uses a Universal Robots UR5e cobot with a Robotiq ePick suction gripper. The cobot picks the chosen PVC pipe fittings from the purple tray in the middle and places them on the left or right table. Cosmos 3 reads the task prompt and decides which fittings to pick, in what order, and which table each one goes to. It also chooses the drop point on that table: a point near the center of the table, unless the task asks for a specific placement.

<img src="images/BinPickingScene.png" alt="Intelligent Bin Picking Scene" width="600">

The camera is mounted on the stand above the robot and looks straight down at the bin. Use its view as a reference when writing task prompts:

<img src="images/frame_rgb.png" alt="Bin scene, overhead camera view" width="500">

Each fitting has a color (red, green, blue, cyan, pink, or gray) and a shape (elbow, cross, tee, or straight). A prompt can refer to fittings by color, shape, position in the bin (for example, leftmost or top row), relation to another fitting (for example, the fitting closest to the red elbow), or any combination of these.

### Running a Scenario

Open the model and simulate:

```matlab
modelName = "IntelligentBinPickingCosmos";
open_system(modelName)
```

`IntelligentBinPickingCosmos.slx` has a **Task Prompt** block that holds the natural-language task for the run:

<img src="images/TaskPromptBlock.png" alt="Task Prompt block" width="800">

To run a different task, double-click the **Task Prompt** block, replace its **String** parameter with your prompt, and run the simulation again. The **String** parameter is a MATLAB expression, so keep the prompt text in double quotes, for example:

```
"Move the gray elbow fitting to the right table. Move the cyan cross fitting to the left table."
```

### Prompts to Try

The **Expected result** column assumes the shipped layout shown in [Scene Reference](#scene-reference). The animations were recorded on a reshuffled layout (see [Randomizing Object Positions](#randomizing-object-positions)), so spatial prompts might pick different fittings. Each animation shows its prompt on top.

**Color and shape reasoning**

| Prompt | Tests | Expected result |
|---|---|---|
| "Move the gray elbow fitting to the right table. Move the cyan cross fitting to the left table. Leave all other fittings in the bin." | Color and shape | Gray elbow &rarr; right, cyan cross &rarr; left |
| "Move the red tee shaped fitting to the right table. Move the green tee shaped fitting to the left table." | Same shape, told apart by color | Red tee &rarr; right, green tee &rarr; left |
| "Move the pink elbow fitting to left table. Move red tee and blue cross fitting to right table." | Several fittings to both tables | Pink elbow &rarr; left, red tee and blue cross &rarr; right |

<img src="results/01-gray-elbow-cyan-cross.gif" alt="Robot moving the gray elbow and cyan cross fittings" width="568">
<img src="results/02-red-tee-green-tee.gif" alt="Robot moving the red and green tee fittings" width="568">
<img src="results/03-pink-elbow-redtee-bluecross.gif" alt="Robot moving the pink elbow, red tee, and blue cross fittings" width="568">

**Whole-bin tasks**

| Prompt | Tests | Expected result |
|---|---|---|
| "Move all objects to the left table." | Every fitting, no attribute filter | All fittings &rarr; left |

<img src="results/05-all-left.gif" alt="Robot moving all fittings to the left table" width="568">

### Randomizing Object Positions

Each simulation starts with the fixed layout shipped with the original example. To test robustness across different arrangements, click the **Reshuffle Layout** button in `IntelligentBinPickingCosmos.slx`:

<img src="images/ReshuffleLayoutButton.png" alt="Reshuffle Layout button" width="300">

The parts are dropped at random positions over the tray floor, and settle before the robot starts. The camera view updates to the new layout, and the next simulation uses it.

### Recording Video

To record a side view of the simulation, uncomment the **Video To Workspace** block in `Simulink_3D_IBP_Target`. The frames are saved to `vout` in the base workspace.

### Cleanup

When done, run `projectshutdown` to remove paths:

```matlab
projectshutdown
```

## Calling Cosmos 3 from Simulink

![RobotReasonerBlock](images/RobotReasonerBlock.png)

**Task Planner** and **Task Verifier** are both instances of the Robot Reasoner block (`RobotReasonerBlock`, a MATLAB System block in `RobotReasoner.slx`). It has three inputs and one bus output:

| Port | Description |
|---|---|
| **Task Prompt** (in) | Natural-language task, for example, *"Place all elbow fittings on the right table"*. |
| **Image** (in) | Overhead RGB camera frame from Simulation. |
| **Trigger** (in) | A rising edge (0 &rarr; 1) sends a request to Cosmos 3. Between triggers, the block holds its last output. The Trajectory Generator raises it through its **Plan Request** and **Verify Request** outputs. |
| **out** | A Simulink bus with the parsed response. The reasoner selected in the **Reasoner** parameter of the block mask determines its type. |

The Cosmos 3 endpoint is read from the `REASONER_BASE_URL` environment variable by default. You can override it in the block mask.

### What Each Request Contains

Each request combines three inputs. Cosmos 3 returns JSON with points normalized 0-1000 as `[x, y]`, and the reasoner converts it into the output bus:

<img src="images/Cosmos3InputsOutputs.svg" alt="Cosmos 3 reasoner inputs and outputs" width="900">

- **Reasoner Instructions** stay the same between runs. They describe the workspace layout and the JSON format to return, and they live in a text file per reasoner in the repository root (for example, `TaskPlannerInstructions.txt`).
- **Task Prompt** changes between runs and comes from the block input.
- **Camera Image** is the current frame from the overhead camera.

### Task Planner and Task Verifier

The two blocks call the same Cosmos 3 model; they differ only in how the instructions, context, and output format are set up.

- **Task Planner** splits the work into three Cosmos 3 calls on the overhead camera image taken when the plan is requested. **`WorkspaceDetection`** finds the bin and the two tables. **`ObjectDetection`** looks inside the bin and labels each fitting by color and shape. **`TaskPlanner`** then uses these results and `TaskPlannerInstructions.txt` to decide which fittings to move, where to drop them, and in what order. The block outputs this plan, in pixels, on `cosmosTaskPlanBus` as the **Task Plan** output.

  Why three calls? The Task Planner splits detection and planning into separate calls so that each call handles one job and you can inspect each result. For model limitations, see the [Cosmos 3 model card](https://build.nvidia.com/nvidia/cosmos3-nano/modelcard).

- **Task Verifier** sends two images: the frame from the start of the simulation (before) and the image taken when verification is requested (after). The `TaskVerifierInstructions.txt` file asks Cosmos 3 to check whether every object named in the task is at its destination and to reply with `pass` and a one-line `diagnostics` that names any misplaced fittings. The result goes to `cosmosVerifyResultBus`.

To support a new task, subclass `ReasonerBase` and write an instructions file. See `TaskPlanner.m` and `TaskVerifier.m` for examples.

### Re-Plan After a Failed Verification

On a fail, the Trajectory Generator sends the robot home and requests a new plan, up to `maxAttempts` (2, set in `robotSimParams.m`) plan and verify rounds. The simulation stops on a pass or when the limit is reached.

The re-plan loop cannot recover from:

- A fitting placed on the wrong table. Detection only looks in the bin.
- A fitting that keeps failing to pick, such as the small straight fittings. A retry repeats the failure until `maxAttempts` is reached.
- A fitting knocked off a table or out of the workspace.

## Limitations

For known limitations, see the Limitations section in the model card of the Cosmos 3 variant you serve: [Edge](https://huggingface.co/nvidia/Cosmos3-Edge/blob/main/README.md#limitations), [Nano](https://huggingface.co/nvidia/Cosmos3-Nano/blob/main/README.md#limitations), or [Super](https://huggingface.co/nvidia/Cosmos3-Super/blob/main/README.md#limitations).

## Safety

For safety guidance on using Cosmos 3 with robots, see SAFETY.md in the repository of the Cosmos 3 variant you serve: [Edge](https://huggingface.co/nvidia/Cosmos3-Edge/blob/main/SAFETY.md), [Nano](https://huggingface.co/nvidia/Cosmos3-Nano/blob/main/SAFETY.md), or [Super](https://huggingface.co/nvidia/Cosmos3-Super/blob/main/SAFETY.md).

## Conclusions

The Cosmos 3 reasoner and classical robotics work best together. The reasoner interprets the task and the scene, and the classical robotics stack handles motion planning and control, where safety and predictability matter most. Simulation and closed-loop checks make the combined system testable before it moves real hardware.

## References

- [Intelligent Bin Picking System in Simulink Example](https://www.mathworks.com/help/robotics/ug/intelligent-bin-picking-system-in-simulink.html)
- [NVIDIA Cosmos GitHub&reg; Page](https://github.com/nvidia/cosmos)
- [NVIDIA Cosmos 3 Cookbook](https://github.com/NVIDIA/cosmos/blob/main/COOKBOOK.md)
- [Cosmos 3 Reasoning Inference Guide](https://github.com/NVIDIA/cosmos-framework/blob/main/.agents/skills/cosmos3-inference-reasoning/SKILL.md)

## Community Support

[MATLAB Central](https://www.mathworks.com/matlabcentral/)

## License

See [license.txt](license.txt).

## Security

To report a security vulnerability, see [SECURITY.md](SECURITY.md).

Copyright 2026 The MathWorks, Inc.
