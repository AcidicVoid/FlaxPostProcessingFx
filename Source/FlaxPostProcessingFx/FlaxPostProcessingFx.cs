using System;
using FlaxEngine;

namespace FlaxPostProcessingFx
{
    /// <summary>
    /// The sample game plugin.
    /// </summary>
    /// <seealso cref="FlaxEngine.GamePlugin" />
    public class FlaxPostProcessingFx : GamePlugin
    {
        /// <inheritdoc />
        public FlaxPostProcessingFx()
        {
            _description = new PluginDescription
            {
                Name = "My Plugin",
                Category = "Other",
                Author = "Flax Engine",
                AuthorUrl = null,
                HomepageUrl = null,
                RepositoryUrl = "https://github.com/AcidicVoid/FlaxPostProcessingFx",
                Description = "A colection of post-processing effects (HLSL) and materials for Flax Engine.",
                Version = new Version(1, 0),
                IsAlpha = false,
                IsBeta = false,
            };
        }

        /// <inheritdoc />
        public override void Initialize()
        {
            base.Initialize();

            Debug.Log("Hello from plugin code!");
        }

        /// <inheritdoc />
        public override void Deinitialize()
        {
            // Use it to cleanup data

            base.Deinitialize();
        }
    }
}
