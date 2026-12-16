include { toYaml; scenarioConfig; scenarioHash } from './utils.nf'

process CREATE_DATASTORE {
    publishDir { "$projectDir/datastore/${scenario_name}/${scenario_hash}" }, mode: 'copy'

    input:
    val config
    val scenario_name

    output:
    path "params.yaml"
    val scenario_hash, emit: scenario_hash

    script:
    def scenario_cfg = scenarioConfig(config)
    scenario_hash = scenarioHash(config)
    """
    echo "${toYaml(scenario_cfg)}" > params.yaml
    """

}
