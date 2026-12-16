def toYaml(data) {
    def yb = new groovy.yaml.YamlBuilder()
    yb.call(data)
    // PyYAML (YAML 1.1) reads 3.15576E10 as text and 3.15576E+10 as a number: positive exponents get their sign.
    def yaml = yb.toString().replaceAll(/(?m)^((?:[ \t]*- )*[ \t]*(?:[^\s"'#-][^"'#\n]*?: )?)(-?\d+\.\d+)E(\d+)[ \t]*$/, '$1$2E+$3')
    return yaml.replace('\\', '\\\\').replace('"', '\\"').replace('$', '\\$').replace('`', '\\`')
}

def canonicalize(data) {
    if (data instanceof Map) {
        return new TreeMap(data.collectEntries { k, v -> [(k): canonicalize(v)] })
    } else if (data instanceof List) {
        return data.collect { canonicalize(it) }
    }
    return data
}

def computeHash8(data) {
    def json = groovy.json.JsonOutput.toJson(canonicalize(data))
    def digest = java.security.MessageDigest.getInstance("SHA-256").digest(json.getBytes("UTF-8"))
    def hex = digest.collect { String.format("%02x", it) }.join()
    return hex[-8..-1]
}

// the part of the config that identifies the case (and so the datastore folder)
def scenarioConfig(config) {
    return config.findAll { k, v -> !(k in ['name', 'simulator_config', 'surrogate', 'uq', 'analysis']) }
}

def scenarioHash(config) {
    return computeHash8(scenarioConfig(config))
}

// the folder of a scenario in the datastore
def scenarioDir(config, scenario_name, project_dir) {
    return file("${project_dir}/datastore/${scenario_name}/${scenarioHash(config)}")
}

def engineName(surrogate_config, training_sampling_config, validation_sampling_config, scenario_hash) {
    // surrogate id: the scenario, its own settings plus the training and validation samples it sees
    def surrogate_hash = computeHash8([
        scenario: scenario_hash,
        surrogate: surrogate_config,
        training: training_sampling_config,
        validation: validation_sampling_config
    ])
    return "engine_${surrogate_config.type.toLowerCase()}_${surrogate_hash}"
}

// the uq results: the engine and the uq options (their folder in decision_support)
def uqHash(engine_name, config) {
    return computeHash8([engine: engine_name, sensitivity: config.uq.sensitivity_opts, propagation: config.uq.propagation_opts])
}

// the analysis of the uq results (its folder inside the uq folder); the figures and their look do not change a number, so a new plot goes into the same folder
def analysisHash(config) {
    return computeHash8([analysis: config.analysis.findAll { key, value -> !(key in ['figures', 'text', 'style', 'plot_options']) }])
}

// a comparison needs the same threshold (or none) for all sites: stops before anything is looked up
def checkThresholds(comparison_file, sites) {
    def thresholds = sites.collect { site ->
        new groovy.yaml.YamlSlurper().parseText(file(site.scenario).text).analysis?.qoi?.threshold?.toDouble()
    }
    if( thresholds.unique().size() == 1 )
        return
    def lines = [sites, thresholds].transpose().collect { site, threshold -> "  ${site.label}: ${threshold ?: 'none'}  (${site.scenario})" }.join('\n')
    error """The comparison needs the same threshold for all sites:

${lines}

Set the same analysis.qoi.threshold (or null) in these scenario files, run each of them again, then run ${comparison_file} again."""
}

// the analysis folder in the datastore that a scenario file gives: the results of its current config, which must exist
def analysisFolder(scenario_file, defaults, project_dir) {
    def yaml_config = new groovy.yaml.YamlSlurper().parseText(file(scenario_file).text) as Map
    if( !yaml_config.name )
        error "${scenario_file} needs a name"
    def (config, surrogate_config, sampling_config) = mergeScenarioConfig(yaml_config, defaults)
    def (engine_name, engine_dir) = resolveEngine(config, config.name, surrogate_config, sampling_config, project_dir)
    def folder = file("${scenarioDir(config, config.name, project_dir)}/decision_support/${uqHash(engine_name, config)}/analysis/${analysisHash(config)}")
    if( !folder.exists() )
        error "no results of ${scenario_file} in ${folder}: run the main workflow with it first"
    return folder.toString()
}

// the engine to use: the one named in uq.engine, else the one the scenario and surrogate settings give (it may not exist yet)
def resolveEngine(scenario_config, scenario_name, surrogate_config, sampling_config, project_dir) {
    def scenario_hash = scenarioHash(scenario_config)
    def models_dir = file("${scenarioDir(scenario_config, scenario_name, project_dir)}/surrogate_models")
    def engine = scenario_config.uq.engine
    if( engine == null )
        engine = engineName(surrogate_config, sampling_config.training, sampling_config.validation, scenario_hash)
    else if( !(engine instanceof CharSequence) )
        error "uq.engine must be an engine name or null, got: ${engine}"
    else if( !file("${models_dir}/${engine}/engine.h5").exists() ) {
        def found = files("${models_dir}/*/engine.h5").collect { it.parent.name }.sort()
        error "uq.engine ${engine} not found in ${models_dir}; available: ${found}"
    }
    return [engine, file("${models_dir}/${engine}")]
}

def modelResults(scenario_dir, sampling_config) {
    return file("${scenario_dir}/model_results/ensemble_results_with_sample_${sampling_config.sampling_method}_size${sampling_config.sample_size}_seed${sampling_config.seed}.h5")
}

def checkKeys(config, defaults, block) {
    def unknown = config.keySet() - defaults.keySet()
    if( unknown )
        error "unknown keys in the ${block} block: ${unknown.sort()}"
}

def mergeSamplingConfig(sampling, defaults) {
    if( sampling?.keySet() != ['training', 'validation'] as Set )
        error "surrogate.sampling needs training and validation, got: ${sampling?.keySet()}"
    def required = ['sample_size', 'sampling_method', 'seed']
    return sampling.collectEntries { name, entry ->
        def missing = required - entry.keySet()
        if( missing )
            error "surrogate.sampling.${name} is missing: ${missing}"
        [(name): defaults + entry]
    }
}

def mergeAnalysisConfig(analysis, defaults) {
    return [levels: defaults.levels] + analysis + [figures: (analysis.figures ?: []).collect { (defaults.plot_options[it.plot] ?: [:]) + it }]
}

def mergeUqConfig(uq, defaults) {
    return defaults + uq + [
        sensitivity_opts: defaults.sensitivity_opts + (uq.sensitivity_opts ?: [:]),
        propagation_opts: defaults.propagation_opts + (uq.propagation_opts ?: [:])
    ]
}

def mergeSurrogateConfig(surrogate, defaults) {
    return defaults + surrogate + [
        pce_opts: defaults.pce_opts + (surrogate.pce_opts ?: [:]),
        gp_opts: defaults.gp_opts + (surrogate.gp_opts ?: [:])
    ]
}

// the yaml with the defaults filled in, the surrogate settings without their sampling, and the sampling config
def mergeScenarioConfig(config, defaults) {
    config.communication_sdh = defaults.communication_sdh + config.communication_sdh
    config.model = defaults.model + config.model + [project_name: config.name]
    config.simulator_config = defaults.simulator_config + config.simulator_config
    checkKeys(config.uq ?: [:], defaults.uq, 'uq')
    config.uq = mergeUqConfig(config.uq ?: [:], defaults.uq)
    if( config.analysis )
        config.analysis = mergeAnalysisConfig(config.analysis, defaults.analysis)
    def sampling_config = mergeSamplingConfig(config.surrogate.sampling, defaults.sampling)
    config.surrogate = mergeSurrogateConfig(config.surrogate, defaults.surrogate)
    def surrogate_config = config.surrogate.findAll { k, v -> k != 'sampling' }
    return [config, surrogate_config, sampling_config]
}
