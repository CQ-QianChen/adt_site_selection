# ACTION Twin

An actionable digital twin framework for decision support in the site selection of nuclear waste disposal. It integrates
site and nuclide data, nuclide transport simulations, surrogate models and uncertainty quantification in a
reproducible, traceable and extensible way.

This repository includes two demonstrators supporting the paper:

- **Demonstrator 1** ([scenario](./scenario/Demonstrator1_concentration.yaml)): nuclide concentration at a claystone
  site in Lower Saxony.
- **Demonstrator 2** ([comparison](./scenario/comparison/Case3.yaml)): a comparison of candidate sites in different
  host rocks.

In addition, the individual steps of the framework can be used on their own for specific tasks, such as
fetching site data, running a single simulation or training a surrogate (see
[examples](#running-individual-steps)).

This computational framework was developed using the
[SHOWME.how](https://mbd-rwth.github.io/showmehow/) approach.

<p align="left">
  <img src="assets/showmehow_logo.svg" alt="SHOWME.how" height="64">
  &nbsp;&nbsp;&nbsp;
  <img src="assets/logo_mbd_rgb.png" alt="MBD – RWTH Aachen University" height="64">
</p>

## Prerequisites

- a conda distribution, such as [Miniforge](https://conda-forge.org/download/)
- Docker or Apptainer (recommended)

## Setup

Create the environment from [`environment.yml`](./environment.yml):

```bash
conda env create -f environment.yml
conda activate adt_site_selection
```

Once set up, the framework can be used in three ways:

1. [Running a scenario](#running-a-scenario), from start to end.
2. [Comparing scenarios](#comparing-scenarios), such as candidate sites at different locations.
3. [Running individual steps](#running-individual-steps), such as trying a new model or surrogate setup.

## Running a scenario

A scenario configuration describes one site study from start to end: which site and nuclides to consider, which
parameters are uncertain, how the model is set up, how the surrogate is trained, and which decision support tasks and
analyses to run. It puts the [step configurations](#running-individual-steps) together in one YAML file. To
write a new one, we suggest copying one from [`scenario/`](./scenario/) and changing what is needed. Its blocks are
described in the [reference](#scenario-configuration).

We recommend running in containers, as this makes the results reproducible. The containers are prebuilt and
downloaded on the first run. For example, to run Demonstrator 1 with Docker:

```bash
nextflow run main.nf --config_file scenario/Demonstrator1_concentration.yaml --containerized
```

With Apptainer, for example on a cluster:

```bash
nextflow run main.nf --config_file scenario/Demonstrator1_concentration.yaml --containerized -profile apptainer
```

Without containers, each step runs in a conda environment, which is built on the first run and reused
afterwards:

```bash
nextflow run main.nf --config_file scenario/Demonstrator1_concentration.yaml
```

The results are written to `datastore/` (see [Results and datastore](#results-and-datastore)).

> [!TIP]
> By default at most 4 CPUs are used. On a larger machine, add `--max_cpus 32` (or higher, based on availability) to
> run the model ensembles much faster.

## Comparing scenarios

Multiple scenarios or sites can be compared in one report, as in Demonstrator 2:

```bash
nextflow run main.nf --comparison_file scenario/comparison/Case3.yaml
```

The comparison file lists the scenario configurations to compare. Before comparing, make sure that:

- each scenario has been [run](#running-a-scenario), including its analysis
- all scenarios use the same threshold (`analysis.qoi.threshold`), or none

## Running individual steps

Each step can also run on its own, for example to only fetch site data, run a single simulation or train a surrogate
on existing ensembles. Pass the step with `--step` and its step configuration from
[`examples/`](./examples/):

```bash
# --scenario_dir: folder with the inputs, --outdir: folder for the outputs (both default to scratch/)
nextflow run main.nf --step communication --config_file examples/communication.yaml \
  --scenario_dir scratch --outdir scratch
```

By default, all inputs and outputs are in `scratch/`, so the steps can be chained: each finds the outputs of the
previous one. Inputs whose file names vary, such as sample files, are passed with a flag. All steps with their inputs
and outputs are listed in the [reference](#steps).

For example, to train a surrogate on one ensemble and validate it on another:

```bash
# 1. fetch the site and nuclide data
nextflow run main.nf --step communication --config_file examples/communication.yaml

# 2. draw the training samples
nextflow run main.nf --step sampling --config_file examples/sampling.yaml
# change the sampling block (size, method, seed), then draw the validation samples
nextflow run main.nf --step sampling --config_file examples/sampling.yaml

# 3. run one model ensemble per sample file
nextflow run main.nf --step model_ensemble --config_file examples/model_ensemble.yaml \
  --parameter_samples scratch/sampled_data/<training>.h5
nextflow run main.nf --step model_ensemble --config_file examples/model_ensemble.yaml \
  --parameter_samples scratch/sampled_data/<validation>.h5

# 4. train the surrogate and validate it
nextflow run main.nf --step surrogate_train_validate --config_file examples/surrogate_train_validate.yaml \
  --training_data scratch/model_results/<training>/ensemble_results_with_<training>.h5 \
  --validation_data scratch/model_results/<validation>/ensemble_results_with_<validation>.h5
```

## Results and datastore

Every scenario gets its own folder in `datastore/`. Each level inside it is named by a hash of the configuration behind
it, so when a scenario changes, only the affected levels get a new folder and everything else is reused. For example,
changing the `threshold` in the [`analysis`](#scenario-configuration) block gives a new analysis folder, while the surrogate
and the UQ results are reused. The full layout is shown in the [reference](#datastore).

### Sharing the datastore

The model ensembles are by far the most expensive part of a scenario. By sharing the datastore through Zenodo, we can
reuse surrogates that others have already trained, and run the decision support tasks and analyses right away,
without running a single model ensemble:

```bash
nextflow run main.nf --sync_datastore
```

This downloads the results available on Zenodo, which later runs reuse instead of recomputing them. New local results
are uploaded as a draft, which can be reviewed and published on Zenodo.

The model runs (`model_results/`) are large, so they are always uploaded but only downloaded with `--model_results`:

```bash
nextflow run main.nf --sync_datastore --model_results
```

Uploading needs:

- a [Zenodo token](https://zenodo.org/account/settings/applications/tokens/new/) with the scopes `deposit:write` and
  `deposit:actions`, from an account with edit access to the record
- the token saved in `sync/.token`, or set as `ZENODO_TOKEN`

The Zenodo instance and record are set in [`nextflow.config`](./nextflow.config) by `params.zenodo_url` and
`params.zenodo_record`.

# Reference

## Scenario configuration

A scenario configuration is a YAML file with the following top-level blocks. The files in [`scenario/`](./scenario/)
show complete examples, and the step configurations in [`examples/`](./examples/) the options of each block.

| Block | Description |
|-----|-------------|
| `name` | the scenario name, also its datastore folder |
| `communication_sdh` | the site, and how its rock units and depths are set up |
| `communication_ntd` | the nuclides to consider |
| `uncertain_parameters` | the uncertain rock, nuclide and geometry properties |
| `model` | the setup of the high-fidelity nuclide transport model (OGS) |
| `simulator_config` | how the model ensemble is run, for example in parallel and whether to keep the VTU output files |
| `surrogate` | the surrogate type, its training and validation datasets, and the output it predicts |
| `uq` | which uncertainty analyses to run (sensitivity, propagation) |
| `analysis` | what the report shows, for example the threshold and the locations |

## Datastore

The data and results of each scenario are stored in its own folder, with one level per stage of the chain:

```
datastore/<scenario_name>/<scenario_hash>/
├── params.yaml
├── site_data/
├── rock_data/
├── geometry/
├── nuclide_emitted_energy_data/
├── nuclide_sorption_data/
├── nuclide_species_data/
├── nuclide_water_diffusivity_data/
├── sampled_data/
├── model_results/
├── surrogate_models/
│   └── <engine>/
└── decision_support/
    └── <uq_hash>/
        ├── sensitivity.h5
        ├── propagation.h5
        └── analysis/
            └── <analysis_hash>/
                ├── figures/
                ├── report.pdf
                └── ...
```

Each level is named by a hash of the configuration it depends on:

| Folder | New folder when this changes |
|--------|------------------------------|
| `<scenario_hash>` | the site, nuclides, uncertain parameters or model |
| `<engine>` | the surrogate settings or the training and validation sampling |
| `<uq_hash>` | the sensitivity or propagation options |
| `<analysis_hash>` | the quantity of interest and its threshold (`qoi`) or the locations (`labels`), but not the figures |

A new folder at one level also gives new folders at all levels below it, while the old folders are kept.

## Steps

Each step with a short description, its step configuration in [`examples/`](./examples/), its inputs and
outputs, and the command to run it. Folder inputs and outputs are relative to `scratch/` (see
[Running individual steps](#running-individual-steps)).

### 1. `communication_sdh`

Fetches the site, rock and geometry data from the Smart Data Hub.

- Step configuration: [communication_sdh.yaml](./examples/communication_sdh.yaml)
- Outputs:
  - `site_data/`
  - `rock_data/`
  - `geometry/`

```bash
nextflow run main.nf --step communication_sdh --config_file examples/communication_sdh.yaml
```

### 2. `communication_ntd`

Fetches the nuclide data from NucTransportDB for the rock units of the site.

- Step configuration: [communication_ntd.yaml](./examples/communication_ntd.yaml)
- Inputs:
  - `site_data/`
- Outputs:
  - `nuclide_emitted_energy_data/`
  - `nuclide_sorption_data/`
  - `nuclide_species_data/`
  - `nuclide_water_diffusivity_data/`

```bash
nextflow run main.nf --step communication_ntd --config_file examples/communication_ntd.yaml
```

### 3. `communication`

Runs `communication_sdh` and `communication_ntd` one after the other.

- Step configuration: [communication.yaml](./examples/communication.yaml)
- Outputs:
  - `site_data/`
  - `rock_data/`
  - `geometry/`
  - `nuclide_emitted_energy_data/`
  - `nuclide_sorption_data/`
  - `nuclide_species_data/`
  - `nuclide_water_diffusivity_data/`

```bash
nextflow run main.nf --step communication --config_file examples/communication.yaml
```

### 4. `sampling`

Draws samples of the uncertain parameters.

- Step configuration: [sampling.yaml](./examples/sampling.yaml)
- Inputs:
  - `rock_data/`
  - `geometry/`
  - `nuclide_sorption_data/`
  - `nuclide_water_diffusivity_data/`
- Outputs:
  - `sampled_data/<sample>.h5`

```bash
nextflow run main.nf --step sampling --config_file examples/sampling.yaml
```

### 5. `model`

Runs one simulation with the best estimate of every parameter.

- Step configuration: [model.yaml](./examples/model.yaml)
- Inputs:
  - `site_data/`
  - `rock_data/`
  - `geometry/`
  - `nuclide_emitted_energy_data/`
  - `nuclide_sorption_data/`
  - `nuclide_species_data/`
  - `nuclide_water_diffusivity_data/`
- Outputs:
  - `model_results/`

```bash
nextflow run main.nf --step model --config_file examples/model.yaml
```

### 6. `model_ensemble`

Runs one simulation per sample.

- Step configuration: [model_ensemble.yaml](./examples/model_ensemble.yaml)
- Inputs:
  - `site_data/`
  - `rock_data/`
  - `geometry/`
  - `nuclide_emitted_energy_data/`
  - `nuclide_sorption_data/`
  - `nuclide_species_data/`
  - `nuclide_water_diffusivity_data/`
  - the sample file given with `--parameter_samples`
- Outputs:
  - `model_results/<sample>/`

```bash
nextflow run main.nf --step model_ensemble --config_file examples/model_ensemble.yaml \
  --parameter_samples scratch/sampled_data/<sample>.h5
```

### 7. `surrogate_train`

Trains a surrogate on a model ensemble.

- Step configuration: [surrogate_train.yaml](./examples/surrogate_train.yaml)
- Inputs:
  - `rock_data/`
  - `geometry/`
  - `nuclide_water_diffusivity_data/`
  - the ensemble results given with `--training_data`
- Outputs:
  - `surrogate_models/engine/`

```bash
nextflow run main.nf --step surrogate_train --config_file examples/surrogate_train.yaml \
  --training_data scratch/model_results/<sample>/ensemble_results_with_<sample>.h5
```

### 8. `surrogate_train_validate`

Trains a surrogate on one model ensemble and validates it on another.

- Step configuration: [surrogate_train_validate.yaml](./examples/surrogate_train_validate.yaml)
- Inputs:
  - `rock_data/`
  - `geometry/`
  - `nuclide_water_diffusivity_data/`
  - the ensemble results given with `--training_data`
  - the ensemble results given with `--validation_data`
- Outputs:
  - `surrogate_models/engine/`, including `validation_metrics.json`

```bash
nextflow run main.nf --step surrogate_train_validate --config_file examples/surrogate_train_validate.yaml \
  --training_data scratch/model_results/<training>/ensemble_results_with_<training>.h5 \
  --validation_data scratch/model_results/<validation>/ensemble_results_with_<validation>.h5
```

### 9. `sensitivity`

Computes the Sobol sensitivity indices with the surrogate.

- Step configuration: [sensitivity.yaml](./examples/sensitivity.yaml)
- Inputs:
  - the surrogate given with `--engine` (default `scratch/surrogate_models/engine`)
- Outputs:
  - `decision_support/sensitivity.h5`

```bash
nextflow run main.nf --step sensitivity --config_file examples/sensitivity.yaml
```

### 10. `propagation`

Propagates the input uncertainty through the surrogate.

- Step configuration: [propagation.yaml](./examples/propagation.yaml)
- Inputs:
  - the surrogate given with `--engine` (default `scratch/surrogate_models/engine`)
- Outputs:
  - `decision_support/propagation.h5`

```bash
nextflow run main.nf --step propagation --config_file examples/propagation.yaml
```

### 11. `analysis`

Computes the statistics, draws the figures and writes the report.

- Step configuration: [analysis.yaml](./examples/analysis.yaml)
- Inputs:
  - `rock_data/`
  - `geometry/`
  - `nuclide_water_diffusivity_data/`
  - the surrogate given with `--engine` (default `scratch/surrogate_models/engine`)
  - the file given with `--sensitivity` (default `scratch/decision_support/sensitivity.h5`)
  - the file given with `--propagation` (default `scratch/decision_support/propagation.h5`)
- Outputs:
  - `decision_support/analysis/<analysis_hash>/`, including `report.pdf`

```bash
nextflow run main.nf --step analysis --config_file examples/analysis.yaml
```
