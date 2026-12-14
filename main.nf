#!/usr/bin/env nextflow

include { CREATE_DATASTORE } from './modules/create_datastore.nf'
include { COMMUNICATION_SDH } from './modules/communication_sdh.nf'
include { COMMUNICATION_NTD } from './modules/communication_ntd.nf'
include { SAMPLING as SAMPLING_TRAINING; SAMPLING as SAMPLING_VALIDATION } from './modules/sampling.nf'
include { MODEL as MODEL_TRAINING; MODEL as MODEL_VALIDATION } from './modules/model.nf'
include { SURROGATE } from './modules/surrogate.nf'
include { SENSITIVITY } from './modules/sensitivity.nf'
include { PROPAGATION } from './modules/propagation.nf'
include { ANALYSIS } from './modules/analysis.nf'
include { REPORT; COMPARE } from './modules/report.nf'
include { SYNC } from './modules/sync.nf'
include { mergeDefaults; resolveEngine; modelResults; uqHash; analysisHash; analysisFolder; checkThresholds } from './modules/utils.nf'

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
            sensitivity_opts: [:],
            propagation: false,
            propagation_opts: [:]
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

    def (scenario_config, surrogate_config, sampling_config) = mergeDefaults(yaml_config, defaultsConfig())

    CREATE_DATASTORE(
        scenario_config,
        scenario_name
    )

    COMMUNICATION_SDH(
        scenario_config.communication_sdh,
        scenario_name,
        CREATE_DATASTORE.out.hash8
    )

    COMMUNICATION_NTD(
        scenario_config.communication_ntd,
        scenario_name,
        CREATE_DATASTORE.out.hash8,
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
        def scenario_dir = engine_dir.parent.parent
        def training_results = modelResults(scenario_dir, sampling_config.training)
        def validation_results = modelResults(scenario_dir, sampling_config.validation)
        def training_data = channel.value(training_results)
        def validation_data = channel.value(validation_results)

        if( !training_results.exists() ) {
            SAMPLING_TRAINING(
                scenario_config.uncertain_parameters,
                sampling_config.training,
                scenario_name,
                CREATE_DATASTORE.out.hash8,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data
            )

            MODEL_TRAINING(
                scenario_config.model,
                scenario_name,
                CREATE_DATASTORE.out.hash8,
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
                scenario_config.uncertain_parameters,
                sampling_config.validation,
                scenario_name,
                CREATE_DATASTORE.out.hash8,
                COMMUNICATION_SDH.out.geometry,
                COMMUNICATION_SDH.out.rock_data,
                COMMUNICATION_NTD.out.nuclide_sorption_data,
                COMMUNICATION_NTD.out.nuclide_water_diffusivity_data
            )

            MODEL_VALIDATION(
                scenario_config.model,
                scenario_name,
                CREATE_DATASTORE.out.hash8,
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

        SURROGATE(
            surrogate_config,
            scenario_config.uncertain_parameters,
            scenario_name,
            CREATE_DATASTORE.out.hash8,
            sampling_config.training,
            sampling_config.validation,
            COMMUNICATION_SDH.out.geometry,
            COMMUNICATION_SDH.out.rock_data,
            COMMUNICATION_NTD.out.nuclide_water_diffusivity_data,
            training_data,
            validation_data
        )
        engine = SURROGATE.out.engine
    }

    // uq results already in the datastore are not computed again
    def uq_dir = "${engine_dir.parent.parent}/decision_support/${uq_hash}"
    def sensitivity = channel.value(file("${uq_dir}/sensitivity.h5"))
    def propagation = channel.value(file("${uq_dir}/propagation.h5"))

    if( scenario_config.uq.sensitivity && !file("${uq_dir}/sensitivity.h5").exists() ) {
        SENSITIVITY(
            scenario_config.uq.sensitivity_opts,
            scenario_name,
            CREATE_DATASTORE.out.hash8,
            uq_hash,
            engine
        )
        sensitivity = SENSITIVITY.out.sensitivity
    }

    if( scenario_config.uq.propagation && !file("${uq_dir}/propagation.h5").exists() ) {
        PROPAGATION(
            scenario_config.uq.propagation_opts,
            scenario_name,
            CREATE_DATASTORE.out.hash8,
            uq_hash,
            engine
        )
        propagation = PROPAGATION.out.propagation
    }

    if( scenario_config.analysis ) {
        if( !scenario_config.uq.sensitivity || !scenario_config.uq.propagation )
            error "analysis needs uq.sensitivity and uq.propagation to be true"
        ANALYSIS(
            file("$moduleDir/decision_support_analysis/analyze.py"),
            scenario_config,
            scenario_name,
            CREATE_DATASTORE.out.hash8,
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
            file("$moduleDir/decision_support_report/build.py"),
            ANALYSIS.out.analysis,
            scenario_name,
            CREATE_DATASTORE.out.hash8,
            uq_hash,
            analysis_hash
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

workflow {
    if( params.comparison_file )
        compare()
    else if( params.sync_datastore )
        sync_datastore()
    else
        scenario()
}
