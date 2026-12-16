#!/usr/bin/env nextflow

include { CREATE_DATASTORE } from './modules/create_datastore.nf'
include { COMMUNICATION_SDH } from './modules/communication_sdh.nf'
include { COMMUNICATION_NTD } from './modules/communication_ntd.nf'
include { SAMPLING; SAMPLING as SAMPLING_TRAINING; SAMPLING as SAMPLING_VALIDATION } from './modules/sampling.nf'
include { MODEL; MODEL_ENSEMBLE; MODEL_ENSEMBLE as MODEL_TRAINING; MODEL_ENSEMBLE as MODEL_VALIDATION } from './modules/model.nf'
include { SURROGATE_TRAIN; SURROGATE_TRAIN_VALIDATE } from './modules/surrogate.nf'
include { SENSITIVITY } from './modules/sensitivity.nf'
include { PROPAGATION } from './modules/propagation.nf'
include { ANALYSIS } from './modules/analysis.nf'
include { REPORT; COMPARE } from './modules/report.nf'
include { SYNC } from './modules/sync.nf'
include { mergeScenarioConfig; mergeSurrogateConfig; mergeUqConfig; mergeAnalysisConfig; scenarioDir; resolveEngine; modelResults; uqHash; analysisHash; analysisFolder; checkThresholds } from './modules/utils.nf'

def defaultsConfig() {
    return [
        communication_sdh: [
            sampling_functions_by_property: [
                electrical_resistivity: 'generate_lognorm',
                intrinsic_permeability: 'generate_lognorm'
            ]
        ],
        sampling: [
            save_file_type: 'HDF5'
        ],
        model: [
            create_meshes: true,
            mesh_dimension: 1,
            process_variables: ['pressure', 'concentration'],
            secondary_variables: ['Flux'],
            sim_setup: [
                timeloop: [
                    processes: [
                        nonlinear_solver_name: 'basic_picard',
                        convergence_type: 'PerComponentDeltaX',
                        norm_type: 'NORM2',
                        time_discretization: 'BackwardEuler',
                        time_stepping: [
                            type: 'FixedTimeStepping',
                            t_initial: 0.0,
                            t_end: 31557600000000.0,
                            time_step: [31557600.0, 315576000.0, 3155760000.0, 31557600000.0, 315576000000.0],
                            repeat: [100, 90, 90, 90, 90]
                        ]
                    ],
                    output: [
                        repeat: ['10', '9', '9', '9', '9'],
                        each_steps: ['10', '10', '10', '10', '10']
                    ]
                ],
                non_linear_solver: [
                    name: 'basic_picard',
                    type: 'Picard',
                    max_iter: '10',
                    linear_solver: 'general_linear_solver'
                ],
                linear_solver: [
                    name: ['general_linear_solver', 'general_linear_solver', 'general_linear_solver'],
                    kind: ['lis', 'eigen', 'petsc'],
                    prefix: [null, null, 'hc'],
                    solver_type: ['cg', 'SparseLU', 'bcgs'],
                    precon_type: ['jacobi', 'ILUT', 'bjacobi'],
                    max_iteration_step: ['20000', '10000', '20000'],
                    error_tolerance: [1e-16, 1e-14, 1e-8]
                ]
            ],
            get_field_component_index: [0, 1, 2]
        ],
        // levels: shares of the samples whose peak exceeds the threshold that make the exceedance level medium and high; plot_options: options of every figure of a plot type
        analysis: [
            levels: [0.1, 0.2],
            plot_options: [
                timeseries: [log_x: true],
                sobol_heatmap: [log_time: true, log_color: true]
            ]
        ],
        uq: [
            engine: null,
            sensitivity: false,
            sensitivity_opts: [
                method: 'auto',
                n_samples: 1024,
                seed: 0,
                quantity: null,
                aggregated: false,
                depth: null,
                time: null
            ],
            propagation: false,
            propagation_opts: [
                n_samples: 10000,
                seed: 42,
                sampling_method: 'random'
            ]
        ],
        simulator_config: [
            sort_by_index: 2,
            run_mode: 'ensemble',
            save_sampled_data: 'True'
        ],
        surrogate: [
            n_init: null,
            seed: 0,
            pce_opts: [
                type: 'aPCE',
                reg_method: 'FastARDExtended',
                dim_red_method: 'no',
                bootstrap_method: 'fast',
                n_bootstrap_itrs: 1,
                input_transform: 'user'
            ],
            gp_opts: [
                kernel_type: 'Matern',
                isotropy: false,
                auto_select: false,
                n_restarts: 10,
                noisy: true,
                nugget: 1.0e-9,
                normalize_x_method: 'norm',
                transform_y_method: 'norm',
                gpe_reg_method: 'LBFGS',
                dim_red_method: 'no',
                input_transform: 'user'
            ]
        ]
    ]
}

// nextflow run main.nf --config_file scenario/Case3_Claystone.yaml
workflow scenario {
    def yaml_config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    if( !yaml_config.name )
        error "${params.config_file} needs a name: it names the datastore folder of the scenario"
    def scenario_name = yaml_config.name

    def (scenario_config, surrogate_config, sampling_config) = mergeScenarioConfig(yaml_config, defaultsConfig())

    // the datastore folder of the scenario: every module publishes into it or one of its subfolders
    def scenario_dir = scenarioDir(scenario_config, scenario_name, projectDir)

    CREATE_DATASTORE(
        scenario_config,
        scenario_name
    )

    COMMUNICATION_SDH(
        scenario_dir,
        scenario_config.communication_sdh
    )

    COMMUNICATION_NTD(
        scenario_dir,
        scenario_config.communication_ntd,
        COMMUNICATION_SDH.out.site_data,
        scenario_config.communication_sdh.site_name
    )

    // an engine already in the datastore is not trained again
    def (engine_name, engine_dir) = resolveEngine(scenario_config, scenario_name, surrogate_config, sampling_config, projectDir)
    def uq_hash = uqHash(engine_name, scenario_config)
    def analysis_hash = analysisHash(scenario_config)
    def engine = channel.value(engine_dir)

    if( !file("${engine_dir}/engine.h5").exists() ) {
        // model results already in the datastore are used again: no sampling and no model runs for them
        def training_results = modelResults(scenario_dir, sampling_config.training)
        def validation_results = modelResults(scenario_dir, sampling_config.validation)
        def training_data = channel.value(training_results)
        def validation_data = channel.value(validation_results)

        if( !training_results.exists() ) {
            SAMPLING_TRAINING(
                scenario_dir,
                scenario_config.uncertain_parameters,
                sampling_config.training,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data
            )

            MODEL_TRAINING(
                scenario_dir,
                scenario_config.model,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_SDH.out.site_data,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_NTD.out.nuclide_emitted_energy_data,
                COMMUNICATION_NTD.out.nuclide_species_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data,
                SAMPLING_TRAINING.out.sampled_data,
                scenario_config.simulator_config
            )
            training_data = MODEL_TRAINING.out.model_results
        }

        if( !validation_results.exists() ) {
            SAMPLING_VALIDATION(
                scenario_dir,
                scenario_config.uncertain_parameters,
                sampling_config.validation,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data
            )

            MODEL_VALIDATION(
                scenario_dir,
                scenario_config.model,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_SDH.out.site_data,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_NTD.out.nuclide_emitted_energy_data,
                COMMUNICATION_NTD.out.nuclide_species_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data,
                SAMPLING_VALIDATION.out.sampled_data,
                scenario_config.simulator_config
            )
            validation_data = MODEL_VALIDATION.out.model_results
        }

        SURROGATE_TRAIN_VALIDATE(
            "${scenario_dir}/surrogate_models",
            engine_name,
            surrogate_config,
            scenario_config.uncertain_parameters,
            scenario_name,
            COMMUNICATION_SDH.out.geometry,
            COMMUNICATION_SDH.out.rock_data,
            COMMUNICATION_NTD.out.nuclide_water_diffusivity_data,
            training_data,
            validation_data
        )
        engine = SURROGATE_TRAIN_VALIDATE.out.engine
    }

    // uq results already in the datastore are not computed again
    def uq_dir = "${scenario_dir}/decision_support/${uq_hash}"
    def sensitivity = channel.value(file("${uq_dir}/sensitivity.h5"))
    def propagation = channel.value(file("${uq_dir}/propagation.h5"))

    if( scenario_config.uq.sensitivity && !file("${uq_dir}/sensitivity.h5").exists() ) {
        SENSITIVITY(
            uq_dir,
            scenario_config.uq.sensitivity_opts,
            engine
        )
        sensitivity = SENSITIVITY.out.sensitivity
    }

    if( scenario_config.uq.propagation && !file("${uq_dir}/propagation.h5").exists() ) {
        PROPAGATION(
            uq_dir,
            scenario_config.uq.propagation_opts,
            engine
        )
        propagation = PROPAGATION.out.propagation
    }

    if( scenario_config.analysis ) {
        if( !scenario_config.uq.sensitivity || !scenario_config.uq.propagation )
            error "analysis needs uq.sensitivity and uq.propagation to be true"
        ANALYSIS(
            "${uq_dir}/analysis",
            file("$moduleDir/decision_support_analysis/analyze.py"),
            scenario_config,
            CREATE_DATASTORE.out.scenario_hash,
            uq_hash,
            analysis_hash,
            engine,
            propagation,
            sensitivity,
            COMMUNICATION_SDH.out.geometry,
            COMMUNICATION_SDH.out.rock_data,
            COMMUNICATION_NTD.out.nuclide_water_diffusivity_data
        )
        REPORT(
            "${uq_dir}/analysis/${analysis_hash}",
            file("$moduleDir/decision_support_report/build.py"),
            ANALYSIS.out.analysis
        )
    }
}

// nextflow run main.nf --comparison_file scenario/comparison/Case3.yaml
workflow compare {
    def spec = new groovy.yaml.YamlSlurper().parseText(file(params.comparison_file).text) as Map
    if( !spec.name || !spec.sites )
        error "${params.comparison_file} needs a name and sites (label and scenario file of each)"
    checkThresholds(params.comparison_file, spec.sites)
    COMPARE(
        file("$moduleDir/decision_support_report/compare.py"),
        file("$moduleDir/decision_support_report/build.py"),
        file("$moduleDir/decision_support_report/data/germany_states.geojson"),
        spec.name,
        spec.title ?: 'Site comparison',
        spec.sites.collect { it.label },
        spec.sites.collect { analysisFolder(it.scenario, defaultsConfig(), projectDir) }
    )
}

// nextflow run main.nf --sync_datastore [--model_results]
workflow sync_datastore {
    SYNC("${projectDir}/datastore", params.zenodo_record, params.zenodo_url, params.model_results)
}

// nextflow run main.nf --step communication_sdh --config_file examples/communication_sdh.yaml --outdir scratch
workflow communication_sdh {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    COMMUNICATION_SDH(
        params.outdir,
        defaultsConfig().communication_sdh + config.communication_sdh
    )
}

// nextflow run main.nf --step communication_ntd --config_file examples/communication_ntd.yaml --scenario_dir scratch --outdir scratch
workflow communication_ntd {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    COMMUNICATION_NTD(
        params.outdir,
        config.communication_ntd,
        file("${params.scenario_dir}/site_data"),
        config.communication_sdh.site_name
    )
}

// nextflow run main.nf --step communication --config_file examples/communication.yaml --outdir scratch
workflow communication {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    COMMUNICATION_SDH(
        params.outdir,
        defaultsConfig().communication_sdh + config.communication_sdh
    )
    COMMUNICATION_NTD(
        params.outdir,
        config.communication_ntd,
        COMMUNICATION_SDH.out.site_data,
        config.communication_sdh.site_name
    )
}

// nextflow run main.nf --step sampling --config_file examples/sampling.yaml --scenario_dir scratch --outdir scratch
workflow sampling {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    SAMPLING(
        params.outdir,
        config.uncertain_parameters,
        defaultsConfig().sampling + config.sampling,
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/nuclide_sorption_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data")
    )
}

// nextflow run main.nf --step model --config_file examples/model.yaml --scenario_dir scratch --outdir scratch
workflow model {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    def defaults = defaultsConfig()
    MODEL(
        params.outdir,
        defaults.model + config.model + [project_name: config.name ?: 'model'],
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/site_data"),
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/nuclide_emitted_energy_data"),
        file("${params.scenario_dir}/nuclide_species_data"),
        file("${params.scenario_dir}/nuclide_sorption_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data"),
        defaults.simulator_config
    )
}

// nextflow run main.nf --step model_ensemble --config_file examples/model_ensemble.yaml --scenario_dir scratch --parameter_samples <sample.h5> --outdir scratch
workflow model_ensemble {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    def defaults = defaultsConfig()
    MODEL_ENSEMBLE(
        params.outdir,
        defaults.model + config.model + [project_name: config.name ?: 'model'],
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/site_data"),
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/nuclide_emitted_energy_data"),
        file("${params.scenario_dir}/nuclide_species_data"),
        file("${params.scenario_dir}/nuclide_sorption_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data"),
        file(params.parameter_samples),
        defaults.simulator_config + config.simulator_config
    )
}

// nextflow run main.nf --step surrogate_train --config_file examples/surrogate_train.yaml --scenario_dir scratch --training_data <results.h5> --outdir scratch
workflow surrogate_train {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    SURROGATE_TRAIN(
        "${params.outdir}/surrogate_models",
        'engine',
        mergeSurrogateConfig(config.surrogate, defaultsConfig().surrogate),
        config.uncertain_parameters,
        config.name ?: 'surrogate',
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data"),
        file(params.training_data)
    )
}

// nextflow run main.nf --step surrogate_train_validate --config_file examples/surrogate_train_validate.yaml --scenario_dir scratch --training_data <results.h5> --validation_data <results.h5> --outdir scratch
workflow surrogate_train_validate {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    SURROGATE_TRAIN_VALIDATE(
        "${params.outdir}/surrogate_models",
        'engine',
        mergeSurrogateConfig(config.surrogate, defaultsConfig().surrogate),
        config.uncertain_parameters,
        config.name ?: 'surrogate',
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data"),
        file(params.training_data),
        file(params.validation_data)
    )
}

// nextflow run main.nf --step sensitivity --config_file examples/sensitivity.yaml --engine scratch/surrogate_models/engine --outdir scratch
workflow sensitivity {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    SENSITIVITY(
        "${params.outdir}/decision_support",
        mergeUqConfig(config.uq, defaultsConfig().uq).sensitivity_opts,
        file(params.engine)
    )
}

// nextflow run main.nf --step propagation --config_file examples/propagation.yaml --engine scratch/surrogate_models/engine --outdir scratch
workflow propagation {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    PROPAGATION(
        "${params.outdir}/decision_support",
        mergeUqConfig(config.uq, defaultsConfig().uq).propagation_opts,
        file(params.engine)
    )
}

// nextflow run main.nf --step analysis --config_file examples/analysis.yaml --scenario_dir scratch --engine scratch/surrogate_models/engine --sensitivity scratch/decision_support/sensitivity.h5 --propagation scratch/decision_support/propagation.h5 --outdir scratch
workflow analysis {
    def config = new groovy.yaml.YamlSlurper().parseText(file(params.config_file).text) as Map
    config.analysis = mergeAnalysisConfig(config.analysis, defaultsConfig().analysis)
    def analysis_hash = analysisHash(config)
    ANALYSIS(
        "${params.outdir}/decision_support/analysis",
        file("$moduleDir/decision_support_analysis/analyze.py"),
        config,
        '',
        '',
        analysis_hash,
        file(params.engine),
        file(params.propagation),
        file(params.sensitivity),
        file("${params.scenario_dir}/geometry"),
        file("${params.scenario_dir}/rock_data"),
        file("${params.scenario_dir}/nuclide_water_diffusivity_data")
    )
    REPORT(
        "${params.outdir}/decision_support/analysis/${analysis_hash}",
        file("$moduleDir/decision_support_report/build.py"),
        ANALYSIS.out.analysis
    )
}

workflow {
    if( params.comparison_file )
        compare()
    else if( params.sync_datastore )
        sync_datastore()
    else if( params.step == 'communication_sdh' )
        communication_sdh()
    else if( params.step == 'communication_ntd' )
        communication_ntd()
    else if( params.step == 'communication' )
        communication()
    else if( params.step == 'sampling' )
        sampling()
    else if( params.step == 'model' )
        model()
    else if( params.step == 'model_ensemble' )
        model_ensemble()
    else if( params.step == 'surrogate_train' )
        surrogate_train()
    else if( params.step == 'surrogate_train_validate' )
        surrogate_train_validate()
    else if( params.step == 'sensitivity' )
        sensitivity()
    else if( params.step == 'propagation' )
        propagation()
    else if( params.step == 'analysis' )
        analysis()
    else if( params.step )
        error "unknown step: ${params.step}"
    else
        scenario()
}
