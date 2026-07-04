# Laser Safety Calculator

The **Laser Safety Calculator** is an interactive tool that evaluates the nominal safety distance for a laser system. Specific for photonic insecticides optical units designed to track and shoot target insects. (https://www.photonicinsecticides.com) It computes key parameters such as the Rayleigh range and the distance behind the focal point where the energy density on a target (simulated by an extremely small "eye" aperture) falls below a specified safety threshold. This allows users to determine the *Nominal Ocular Hazard Distance (NOHD)* for a given laser configuration.

## Functionality

The calculator uses several input parameters, adjustable via interactive sliders:

- **Max Focal Length:** Maximum focal length (from 0.5 m to 10 m).
- **Selected Focal Length:** A specific focal length value within the above range for which output values are computed.
- **Wavelength:** Laser wavelength in nanometers.
- **M² (Beam Quality):** A factor representing the beam quality.
- **Beam Radius (w<sub>in</sub>):** The input beam radius at the lens in millimeters (adjustable up to 50 mm).
- **Laser Power:** The laser output power in Watts.
- **Exposure Time:** The duration for which the laser is on (in seconds, minimum 0.001 s).

For worst-case analysis the hazard is evaluated at the **peak on-axis radiant exposure** of the Gaussian beam, `F(x) = 2·P·t / (π·w(x)²)` — the highest fluence any point on the beam axis can receive.

> **Correctness note:** earlier versions approximated this peak with an infinitesimal 1×10⁻¹⁰ m "eye" aperture and a 1 cm grid search starting at `x = zR`. That approach is numerically unstable — the term `1 − exp(−2r²/w²)` loses all precision to floating-point cancellation for a large beam and underflows to zero (falsely "safe") — and the `x = zR` start can skip crossings nearer the waist. At the default settings it reported a safe distance of ~4.38 m instead of the correct ~5.04 m, i.e. it **under**-reported the hazard zone. The safe distance is now solved analytically (see below), which is exact and robust.

## Calculation Steps

The safety calculator performs the following computations. The formulas are embedded as screenshots, so they render nicely:

1. **Rayleigh Range Calculation**

   The Rayleigh range (denoted as *z<sub>R</sub>*) is calculated with the formula:

   ![Rayleigh Range Formula](rayleigh_range_formula.png)

   where:
   - *M²* is the beam quality factor.
   - *λ* is the wavelength (in meters).
   - *f* is the focal length (in meters).
   - *w<sub>in</sub>* is the input beam radius (in meters).

2. **Beam Waist Calculation**

   The beam waist at the focal point (denoted as *w<sub>0</sub>*) is given by:

   ![Beam Waist Formula](beam_waist_formula.png)

3. **Beam Radius as a Function of Distance**

   The beam radius *w(x)*, at a distance *x* behind the focal point, is determined by:

   ![Beam Radius Formula](beam_radius_formula.png)

4. **Power Enclosed in a Circular Aperture**

   The fraction of beam power captured by a circular aperture (representing the "eye") is computed using:

   ![Enclosed Power Formula](enclosed_power_formula.png)

5. **Energy Density Calculation**

   The energy density *E* (in J/m²) delivered to the eye over an exposure time *t* is calculated as:

   ![Energy Density Formula](energy_density_formula.png)

   where:
   - *P* is the laser power.
   - *t* is the exposure time.
   - *r* is the eye radius.

6. **Nominal Safety Distance**

   The safe distance *x* behind the focal point is found by solving *F(x) = MPE* (10,000 J/m²) directly. With *w(x)² = w₀²(1 + (x/z_R)²)* this gives a closed form:

   *x = z_R · √(F₀ / MPE − 1)*, where *F₀ = 2·P·t / (π·w₀²)* is the peak fluence at the waist (and *x = 0* when the beam is already eye-safe there). The Nominal Safety Distance is then: Nominal Safety Distance = f + x

## How to Run and Dependencies

### Dependencies

This project is written in **Python 3.x**. You will also need:
- **NumPy** – for numerical calculations  
- **Matplotlib** – for plotting and interactive sliders  

Install them via pip:

```bash
pip install numpy matplotlib
python laser_safety_calculator.py
```

## Screenshots

Below are example screenshots of the program in action:

### Focal Point = 1.3 m
![Screenshot 1](screenshot_13_4.png)  
![Screenshot 2](screenshot_13_8.png)

As we can see from the screenshots above, by increasing the initial beam size, we can make the nominal safety zone very small.

### Focal Point = 10 m
![Screenshot 3](screenshot_10_50.png)

As we can see from the screenshots above, when putting the focal point at 10 meter, for example if we want to shoot up from a cart below a tree, up into the canope, where certain insects may be present, or may have put their eggs, the nominal safety zone is still a very workable number.
We can make the nominal saferty zone so small because we are free to increase our initial beam size. These optics will be more expensive, but are possible.

## Conclusion

The results demonstrate that the nominal safety zone is not much wider for a 1.3 m focal point. Even with an 10 m focal point, the safety distance remains feasible when combined with additional safety sensors. This indicates that the laser system can be made safe across a range of configurations with appropriate sensor integration and safety measures.
