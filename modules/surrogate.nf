include { toYaml } from './utils.nf'

process SURROGATE_TRAIN {
    conda "$projectDir/surrogate/environment.yaml"
    publishDir { outdir }, mode: 'copy'

    input:
    val outdir
    val engine_name
    val config
    val uncertain_parameters
    val scenario_name
    path geometry
    path rock_data
    path nuclide_water_diffusivity_data
    path training_data

    output:
    path "${engine_name}", emit: engine

    script:
    """
    echo "${toYaml(config)}" > config.yaml
    echo "${toYaml([uncertain_parameters: uncertain_parameters])}" > uncertain_parameters.yaml

    python -m nuctrans_fastuq.surrogate.train_surrogate \
      --config config.yaml \
      --scenario_name ${scenario_name} \
      --uncertain_parameters uncertain_parameters.yaml \
      --training_data ${training_data} \
      --scenario_folder . \
      --engine_folder ${engine_name}
    """
}

process SURROGATE_TRAIN_VALIDATE {
    conda "$projectDir/surrogate/environment.yaml"
    publishDir { outdir }, mode: 'copy'

    input:
    val outdir
    val engine_name
    val config
    val uncertain_parameters
    val scenario_name
    path geometry
    path rock_data
    path nuclide_water_diffusivity_data
    path training_data
    path validation_data

    output:
    path "${engine_name}", emit: engine

    script:
    """
    echo "${toYaml(config)}" > config.yaml
    echo "${toYaml([uncertain_parameters: uncertain_parameters])}" > uncertain_parameters.yaml

    python -m nuctrans_fastuq.surrogate.train_surrogate \
      --config config.yaml \
      --scenario_name ${scenario_name} \
      --uncertain_parameters uncertain_parameters.yaml \
      --training_data ${training_data} \
      --validation_data ${validation_data} \
      --scenario_folder . \
      --engine_folder ${engine_name}
    """
}
