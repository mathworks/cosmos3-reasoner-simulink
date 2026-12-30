# Set Up the Cosmos 3 vLLM Server

NVIDIA&reg; Cosmos&trade; 3 runs on a separate OpenAI&reg;-compatible server, not inside
MATLAB&reg;. This project uses [vLLM](https://docs.vllm.ai/), a popular open-source inference engine;
the steps below set it up in Docker&reg;. You can also use other integrations,
such as those listed in the Cosmos 3
[quickstart guide](https://docs.nvidia.com/cosmos/latest/cosmos3/quickstart_guide.html).

## Requirements

- **GPU host:** a Linux&reg; machine with an NVIDIA GPU and current drivers. Run all commands
  below on this machine.
- **Hugging Face&reg; account:** with the Cosmos 3 model license accepted and an access token.
  vLLM downloads the weights from [Hugging Face](https://huggingface.co/).
- **Model variant:** Cosmos 3 ships in three variants, each with different GPU requirements:
  Cosmos3-Edge (4B), Cosmos3-Nano (16B), and Cosmos3-Super (64B). The
  [Cosmos 3 Model Matrix](https://docs.nvidia.com/cosmos/latest/cosmos3/model_matrix.html) lists the recommended NVIDIA hardware for each. This project was tested with Cosmos3-Nano on an NVIDIA RTX&trade; PRO 6000 workstation.

## 1. Install Docker with GPU Support

Install Docker Engine by following the [Docker install guide](https://docs.docker.com/engine/install/) for your Linux distribution.

Docker needs the NVIDIA Container Toolkit for GPU access. It is often already configured;
check with:
```bash
sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi
```

If that fails, add the NVIDIA package repository as described in the
[NVIDIA Container Toolkit install guide](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html),
then install the toolkit and register it with Docker:
```bash
sudo apt-get install -y nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker
```

## 2. Log In to Hugging Face

Install the Hugging Face CLI with pipx, which keeps it out of the system Python&reg;, then log
in with your access token. The token is saved in `~/.cache/huggingface`, which the server
container mounts in the next step.
```bash
sudo apt-get install -y pipx
pipx install "huggingface_hub[cli]"
pipx ensurepath   # then open a new shell so that hf is on PATH
hf auth login
```

## 3. Start the Server

Pull the vLLM server image (~19 GB on first run):
```bash
sudo docker pull vllm/vllm-openai:cosmos3
```

Create an API key for the server. Save it: the MATLAB client needs it.
```bash
export REASONER_API_KEY=$(openssl rand -hex 32)
echo "$REASONER_API_KEY"
```

Start the server in the background. The command below:

- serves `nvidia/Cosmos3-Nano` (swap in the variant your GPU supports),
- caches the weights in `~/.cache/huggingface`, so only the first run downloads them,
- serves on port 8000, the vLLM default,
- requires the API key on the `/v1` endpoints that the client uses.

```bash
sudo docker run -d \
    --name cosmos3-reasoner-vllm \
    --runtime=nvidia --gpus all \
    -e HF_HOME=/root/.cache/huggingface \
    -v $HOME/.cache/huggingface:/root/.cache/huggingface \
    -p 8000:8000 --ipc=host \
    vllm/vllm-openai:cosmos3 \
    nvidia/Cosmos3-Nano --async-scheduling --api-key "$REASONER_API_KEY"
```

Restrict who can reach port 8000. The API key covers only the `/v1`, `/v2`, `/inference`,
and `/cohere` endpoints; other vLLM endpoints, including `/invocations`, accept requests
without it (see [vLLM Security](https://docs.vllm.ai/en/latest/usage/security.html)).

- **Client on this machine:** publish the port on localhost only, `-p 127.0.0.1:8000:8000`.
- **Client on another machine:** allow port 8000 only from the client machines in your network
  firewall. Docker-published ports bypass `ufw` rules on this host (see
  [Docker packet filtering and firewalls](https://docs.docker.com/engine/network/packet-filtering-firewalls/)).

## 4. Check the Server

Follow the logs until you see `Application startup complete.` (press Ctrl+C to stop
following; the server keeps running):
```bash
sudo docker logs -f cosmos3-reasoner-vllm
```

Then confirm the endpoint lists the model:
```bash
curl -H "Authorization: Bearer $REASONER_API_KEY" http://localhost:8000/v1/models
```

## Next Step

Point the MATLAB client at `http://<host>:8000/v1` and give it the API key, as described in
[Set Up the Cosmos 3 Client](../README.md#set-up-the-cosmos-3-client). The client uses
whichever model the endpoint serves, so no client change is needed when you swap variants.
